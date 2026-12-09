# frozen_string_literal: true

class PaymentsProvider < ApplicationRecord
  STRIPE_PROVIDER = "stripe"
  UPI_PROVIDER = "upi"
  RAZORPAY_PROVIDER = "razorpay"
  PAYPAL_PROVIDER = "paypal"
  PROVIDERS = [STRIPE_PROVIDER, UPI_PROVIDER, RAZORPAY_PROVIDER, PAYPAL_PROVIDER].freeze
  PAYPAL_ENVIRONMENTS = %w[sandbox live].freeze
  PAYPAL_CURRENCIES = %w[
    AUD BRL CAD CNY CZK DKK EUR HKD HUF ILS JPY MYR MXN TWD NZD NOK PHP PLN GBP RUB SGD SEK CHF THB USD
  ].freeze
  PAYPAL_ZERO_DECIMAL_CURRENCIES = %w[HUF JPY TWD].freeze
  UPI_ID_REGEX = /\A[a-zA-Z0-9._-]{2,256}@[a-zA-Z][a-zA-Z0-9_-]{2,64}\z/

  store_accessor :settings,
    :upi_id,
    :payee_name,
    :merchant_category_code,
    :enabled_on_invoices,
    :key_id,
    :linked_account_id,
    :platform_fee_percent,
    :route_transfers_enabled,
    :sms_notifications_enabled,
    :webhook_secret,
    :payouts_enabled,
    :payout_account_number,
    :payroll_api_id,
    :payout_upi_id,
    :payout_purpose,
    :payout_queue_if_low_balance,
    :client_id,
    :environment,
    :webhook_id,
    :webhook_client_id,
    :webhook_environment,
    :webhook_url,
    :webhook_error

  belongs_to :company

  before_validation :ensure_settings
  before_validation :normalize_razorpay_settings, if: :razorpay?
  before_validation :normalize_paypal_settings, if: :paypal?

  validates :name, uniqueness: { scope: :company_id }
  validates :name, inclusion: { in: PROVIDERS }
  validates :upi_id, format: { with: UPI_ID_REGEX }, allow_blank: true, if: :upi?
  validates :payee_name, length: { maximum: 100 }, allow_blank: true, if: :upi?
  validates :merchant_category_code, length: { maximum: 4 }, allow_blank: true, if: :upi?
  validates :key_id, length: { maximum: 120 }, allow_blank: true, if: :razorpay?
  validates :key_secret, length: { maximum: 200 }, allow_blank: true, if: :razorpay?
  validates :linked_account_id, length: { maximum: 120 }, allow_blank: true, if: :razorpay?
  validates :platform_fee_percent, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 30 }, allow_blank: true, if: :razorpay?
  validates :webhook_secret, length: { maximum: 200 }, allow_blank: true, if: :razorpay?
  validates :payout_account_number, length: { maximum: 40 }, allow_blank: true, if: :razorpay?
  validates :payroll_api_id, format: { with: /\A[1-9]\d{0,17}\z/ }, allow_blank: true, if: :razorpay?
  validates :payroll_api_key, length: { maximum: 200 }, allow_blank: true, if: :razorpay?
  validates :payout_upi_id, format: { with: UPI_ID_REGEX }, allow_blank: true, if: :razorpay?
  validates :payout_purpose, length: { maximum: 40 }, allow_blank: true, if: :razorpay?
  validates :client_id, length: { maximum: 200 }, allow_blank: true, if: :paypal?
  validates :environment, inclusion: { in: PAYPAL_ENVIRONMENTS }, allow_blank: true, if: :paypal?
  validate :upi_enabled_requires_upi_id, if: :upi?
  validate :razorpay_enabled_requires_credentials, if: :razorpay?
  validate :route_transfers_require_linked_account, if: :razorpay?
  validate :payouts_require_account_and_upi, if: :razorpay?
  validate :paypal_enabled_requires_connection, if: :paypal?

  def self.encrypted_setting(*names)
    names.each do |name|
      define_method(name) do
        ciphertext = settings&.dig("#{name}_ciphertext")
        return decrypt_setting(ciphertext) if ciphertext.present?

        settings&.dig(name.to_s)
      end

      define_method("#{name}=") do |value|
        ensure_settings
        return if value.blank?

        settings.delete(name.to_s)
        settings["#{name}_ciphertext"] = encrypt_setting(value)
      end
    end
  end

  encrypted_setting :key_secret, :webhook_secret, :client_secret, :razorpay_oauth_credentials, :payroll_api_key

  def self.paypal_currency_supported?(currency)
    PAYPAL_CURRENCIES.include?(currency.to_s.upcase)
  end

  def self.paypal_amount_supported?(currency, amount)
    return true if amount.blank?
    return true unless PAYPAL_ZERO_DECIMAL_CURRENCIES.include?(currency.to_s.upcase)

    BigDecimal(amount.to_s).frac.zero?
  rescue ArgumentError
    false
  end

  def upi?
    name == UPI_PROVIDER
  end

  def razorpay?
    name == RAZORPAY_PROVIDER
  end

  def paypal?
    name == PAYPAL_PROVIDER
  end

  def upi_configured?
    upi? && upi_id.present?
  end

  def razorpay_configured?
    razorpay? && key_id.present? && key_secret.present?
  end

  # RazorpayX Payroll (Opfin) uses a numeric API id and key from Payroll Settings.
  # These credentials are separate from the RazorpayX payout key id and secret.
  def payroll_api_configured?
    razorpay? && payroll_api_id.present? && payroll_api_key.present?
  end

  def razorpay_oauth?
    razorpay? && settings.to_h["authentication_mode"] == "oauth"
  end

  def razorpay_oauth_collections_ready?
    razorpay_oauth? && PaymentProviders::RazorpayOauthConnection.new(provider: self, actor: nil).collections_ready?
  end

  def razorpay_collectable?
    enabled_on_invoices? && (razorpay_configured? || razorpay_oauth_collections_ready?)
  end

  def razorpay_oauth_in_use?
    settings.to_h.values_at(
      "razorpay_oauth_credentials", "razorpay_oauth_credentials_ciphertext",
      "oauth_state", "oauth_pending_digest", "oauth_refresh_reservation", "oauth_refresh_uncertain"
    ).any?(&:present?) || (razorpay? && company&.persisted? && company.invoices
      .where("payment_infos -> '#{PaymentProviders::RazorpayPaymentLinkCreation::KEY}' IS NOT NULL").exists?)
  end

  def paypal_configured?
    paypal? && client_id.present? && client_secret.present?
  end

  def paypal_ready_for_invoices?(currency, amount = nil)
    paypal_configured? &&
      connected? &&
      enabled? &&
      enabled_on_invoices? &&
      webhook_id.present? &&
      self.class.paypal_currency_supported?(currency) &&
      self.class.paypal_amount_supported?(currency, amount)
  end

  def paypal_environment
    environment.presence || "live"
  end

  def paypal_sandbox?
    paypal_environment == "sandbox"
  end

  def enabled_on_invoices?
    return true unless settings.key?("enabled_on_invoices")

    ActiveModel::Type::Boolean.new.cast(enabled_on_invoices)
  end

  def route_transfers_enabled?
    ActiveModel::Type::Boolean.new.cast(route_transfers_enabled)
  end

  def sms_notifications_enabled?
    ActiveModel::Type::Boolean.new.cast(sms_notifications_enabled)
  end

  def payouts_enabled?
    ActiveModel::Type::Boolean.new.cast(payouts_enabled)
  end

  def payout_queue_if_low_balance?
    ActiveModel::Type::Boolean.new.cast(payout_queue_if_low_balance)
  end

  private

    def ensure_settings
      self.settings ||= {}
    end

    def upi_enabled_requires_upi_id
      return unless enabled? && upi_id.blank?

      errors.add(:upi_id, :blank)
    end

    def normalize_razorpay_settings
      self.platform_fee_percent = "5" if platform_fee_percent.blank?
      self.platform_fee_percent = BigDecimal(platform_fee_percent).round(2).to_s("F")
      self.payout_purpose = "payout" if payout_purpose.blank?
    rescue ArgumentError
      platform_fee_percent
    end

    def normalize_paypal_settings
      self.client_id = client_id.to_s.strip
      self.environment = environment.to_s.strip.downcase.presence
    end

    def razorpay_enabled_requires_credentials
      return unless enabled? && !razorpay_configured?
      return if razorpay_oauth? && (!enabled_changed? || razorpay_oauth_collections_ready?)

      errors.add(:base, "Razorpay key id and key secret are required")
    end

    def route_transfers_require_linked_account
      return unless route_transfers_enabled? && linked_account_id.blank?

      errors.add(:linked_account_id, :blank)
    end

    def payouts_require_account_and_upi
      return unless payouts_enabled?

      errors.add(:payout_account_number, :blank) if payout_account_number.blank?
      errors.add(:payout_upi_id, :blank) if payout_upi_id.blank?
    end

    def paypal_enabled_requires_connection
      return unless enabled? && !(paypal_configured? && connected?)

      errors.add(:base, "Connect PayPal before enabling it")
    end

    def encrypt_setting(value)
      key_secret_encryptor.encrypt_and_sign(value)
    end

    def decrypt_setting(value)
      key_secret_encryptor.decrypt_and_verify(value)
    rescue ActiveSupport::MessageVerifier::InvalidSignature,
      ActiveSupport::MessageEncryptor::InvalidMessage
      Rails.logger.warn("PaymentsProvider credential decryption failed")
      nil
    end

    def key_secret_encryptor
      ActiveSupport::MessageEncryptor.new(key_secret_encryption_key)
    end

    def key_secret_encryption_key
      Rails.application.key_generator(ENV["PROVIDER_CREDENTIALS_ENCRYPTION_SECRET"].presence || Rails.application.secret_key_base).generate_key("payments_provider_key_secret", 32)
    end
end
