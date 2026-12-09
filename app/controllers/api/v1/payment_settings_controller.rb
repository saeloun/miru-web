# frozen_string_literal: true

class Api::V1::PaymentSettingsController < Api::V1::ApplicationController
  include ActionController::RequestForgeryProtection
  self.allow_forgery_protection = ActionController::Base.allow_forgery_protection

  protect_from_forgery with: :exception,
    only: [:update_paypal, :disconnect_paypal],
    unless: :token_authenticated_request?

  after_action :save_stripe_settings, only: :index

  def index
    authorize :index, policy_class: PaymentSettingsPolicy

    render :index, locals: payment_settings_locals
  end

  def connect_stripe
    authorize :connect_stripe, policy_class: PaymentSettingsPolicy

    account = StripeConnectedAccount.find_or_create_by!(company: current_company)

    render :connect_stripe, locals: { stripe_connected_account: account }
  rescue ActiveRecord::RecordNotUnique
    render :connect_stripe, locals: { stripe_connected_account: current_company.reload.stripe_connected_account }
  rescue Stripe::StripeError => e
    render json: { errors: stripe_connect_error_message(e) }, status: 422
  end

  def destroy
    authorize :destroy, policy_class: PaymentSettingsPolicy

    if stripe_connected_account&.destroy
      render json: { message: "Stripe account disconnected successfully" }, status: 200
    else
      render json: { error: "Failed to disconnect Stripe account" }, status: 422
    end
  end

  def update_upi
    authorize :update_upi, policy_class: PaymentSettingsPolicy

    upi_provider.assign_attributes(upi_provider_attributes)

    if upi_provider.save
      render :index, locals: payment_settings_locals
    else
      render json: { errors: upi_provider.errors.to_hash(true) }, status: 422
    end
  end

  def update_razorpay
    authorize :update_razorpay, policy_class: PaymentSettingsPolicy

    outcome = current_company.with_lock("FOR NO KEY UPDATE") do
      @_razorpay_provider = current_company.payments_providers.find_or_initialize_by(name: PaymentsProvider::RAZORPAY_PROVIDER)
      razorpay_provider.with_lock { save_razorpay_settings }
    end

    case outcome
    when :saved
      render :index, locals: payment_settings_locals
    when :oauth_in_use
      render json: { errors: "Disconnect the Razorpay account connection before saving API keys" }, status: 409
    when :payout_recovery_required
      render json: { code: "razorpay_payout_recovery_required",
                     errors: "Reconcile the outstanding salary payout before changing the RazorpayX funding account or mode" }, status: 422
    else
      render json: { errors: razorpay_provider.errors.to_hash(true) }, status: 422
    end
  end

  def update_paypal
    authorize :update_paypal, policy_class: PaymentSettingsPolicy

    paypal_provider.assign_attributes(paypal_provider_attributes)
    paypal_provider.client_secret = paypal_params[:client_secret].to_s.strip

    service = PaymentProviders::PaypalConnectionService.new(provider: paypal_provider, webhook_url: paypal_webhook_url)
    if service.process
      render :index, locals: payment_settings_locals
    else
      render json: { errors: service.error }, status: 422
    end
  end

  def disconnect_paypal
    authorize :disconnect_paypal, policy_class: PaymentSettingsPolicy

    provider = current_company.payments_providers.find_by(name: PaymentsProvider::PAYPAL_PROVIDER)
    return render json: { errors: "PayPal is not connected" }, status: 404 if provider.blank?

    PaymentProviders::PaypalConnectionService.new(provider:).disconnect!
    @_paypal_provider = nil
    render :index, locals: payment_settings_locals
  end

  private

    def save_razorpay_settings
      return :oauth_in_use if razorpay_provider.razorpay_oauth_in_use?

      prior_source = PayrollRazorpayPayout.source_digest(razorpay_provider)
      prior_payroll_api_id = razorpay_provider.payroll_api_id
      razorpay_provider.settings.delete("authentication_mode")
      razorpay_provider.assign_attributes(razorpay_provider_attributes)
      return :payout_recovery_required if payout_source_needed_for_recovery?(prior_source) ||
        payroll_account_needed_for_open_payments?(prior_payroll_api_id)

      assign_razorpay_secrets_if_present
      razorpay_provider.save ? :saved : :invalid
    end

    def payout_source_needed_for_recovery?(prior_source)
      return false if prior_source.nil? || prior_source == PayrollRazorpayPayout.source_digest(razorpay_provider)

      PayrollRazorpayPayout.open.where(company_id: current_company.id, source_context_digest: prior_source,
        payout_status: "unsent", razorpay_payout_id: nil).where.not(submitted_at: nil).exists?
    end

    def payroll_account_needed_for_open_payments?(prior_payroll_api_id)
      return false if prior_payroll_api_id.blank? || prior_payroll_api_id == razorpay_provider.payroll_api_id

      PayrollContractorPayment.where(company_id: current_company.id, status: %w[unknown pending]).exists?
    end

    def stripe_connected_account
      current_company.stripe_connected_account
    end

    def upi_provider
      @_upi_provider ||= current_company.payments_providers.find_or_initialize_by(name: PaymentsProvider::UPI_PROVIDER)
    end

    def razorpay_provider
      @_razorpay_provider ||= current_company.payments_providers.find_or_initialize_by(name: PaymentsProvider::RAZORPAY_PROVIDER)
    end

    def paypal_provider
      @_paypal_provider ||= current_company.payments_providers.find_or_initialize_by(name: PaymentsProvider::PAYPAL_PROVIDER)
    end

    def quickbooks_connection
      @_quickbooks_connection ||= current_company.quickbooks_connections.active.find_by(
        environment: QuickBooks::Configuration.environment
      )
    end

    def payment_settings_locals
      {
        stripe_connected_account:,
        upi_provider:,
        razorpay_provider:,
        paypal_provider:,
        quickbooks_connection:
      }
    end

    def upi_params
      params.require(:provider).permit(
        :enabled,
        :upi_id,
        :payee_name,
        :merchant_category_code,
        :enabled_on_invoices
      )
    end

    def upi_provider_attributes
      enabled = boolean_type.cast(upi_params[:enabled])
      upi_id = upi_params[:upi_id].to_s.strip
      enabled = false if upi_id.blank?

      {
        connected: upi_id.present?,
        enabled:,
        accepted_payment_methods: ["upi"],
        upi_id:,
        payee_name: upi_params[:payee_name].to_s.strip,
        merchant_category_code: upi_params[:merchant_category_code].to_s.strip,
        enabled_on_invoices: boolean_type.cast(upi_params[:enabled_on_invoices])
      }
    end

    def razorpay_params
      params.require(:provider).permit(
        :enabled,
        :enabled_on_invoices,
        :key_id,
        :key_secret,
        :webhook_secret,
        :linked_account_id,
        :platform_fee_percent,
        :route_transfers_enabled,
        :sms_notifications_enabled,
        :payouts_enabled,
        :payout_account_number,
        :payroll_api_id,
        :payroll_api_key,
        :payout_upi_id,
        :payout_purpose,
        :payout_queue_if_low_balance
      )
    end

    def razorpay_provider_attributes
      key_id = razorpay_params.key?(:key_id) ? razorpay_params[:key_id].to_s.strip : razorpay_provider.key_id.to_s.strip
      secret = razorpay_params[:key_secret].to_s.strip

      attrs = {
        connected: key_id.present? && (secret.present? || razorpay_provider.key_secret.present?),
        enabled: razorpay_params.key?(:enabled) ? boolean_type.cast(razorpay_params[:enabled]) : razorpay_provider.enabled?,
        accepted_payment_methods: ["razorpay"],
        enabled_on_invoices: razorpay_params.key?(:enabled_on_invoices) ? boolean_type.cast(razorpay_params[:enabled_on_invoices]) : razorpay_provider.enabled_on_invoices?,
        key_id:,
        linked_account_id: razorpay_params.key?(:linked_account_id) ? razorpay_params[:linked_account_id].to_s.strip : razorpay_provider.linked_account_id.to_s.strip,
        platform_fee_percent: razorpay_params.key?(:platform_fee_percent) ? razorpay_params[:platform_fee_percent].to_s.strip : razorpay_provider.platform_fee_percent.to_s.strip,
        route_transfers_enabled: razorpay_params.key?(:route_transfers_enabled) ? boolean_type.cast(razorpay_params[:route_transfers_enabled]) : razorpay_provider.route_transfers_enabled?,
        sms_notifications_enabled: razorpay_params.key?(:sms_notifications_enabled) ? (razorpay_sms_notifications_allowed? && boolean_type.cast(razorpay_params[:sms_notifications_enabled])) : razorpay_provider.sms_notifications_enabled?,
        payouts_enabled: razorpay_params.key?(:payouts_enabled) ? boolean_type.cast(razorpay_params[:payouts_enabled]) : razorpay_provider.payouts_enabled?,
        payout_account_number: razorpay_params.key?(:payout_account_number) ? razorpay_params[:payout_account_number].to_s.strip : razorpay_provider.payout_account_number.to_s.strip,
        payout_upi_id: razorpay_params.key?(:payout_upi_id) ? razorpay_params[:payout_upi_id].to_s.strip : razorpay_provider.payout_upi_id.to_s.strip,
        payout_purpose: razorpay_params.key?(:payout_purpose) ? razorpay_params[:payout_purpose].to_s.strip : razorpay_provider.payout_purpose.to_s.strip,
        payout_queue_if_low_balance: razorpay_params.key?(:payout_queue_if_low_balance) ? boolean_type.cast(razorpay_params[:payout_queue_if_low_balance]) : razorpay_provider.payout_queue_if_low_balance?
      }
      attrs[:payroll_api_id] = razorpay_params[:payroll_api_id].to_s.strip.presence if razorpay_params.key?(:payroll_api_id)

      attrs
    end

    def paypal_webhook_url
      "#{request.base_url}/webhooks/paypal/events"
    end

    def paypal_params
      params.require(:provider).permit(:enabled, :enabled_on_invoices, :client_id, :client_secret, :environment)
    end

    def paypal_provider_attributes
      {
        enabled: paypal_params.key?(:enabled) ? boolean_type.cast(paypal_params[:enabled]) : paypal_provider.enabled?,
        accepted_payment_methods: ["paypal"],
        enabled_on_invoices: paypal_params.key?(:enabled_on_invoices) ? boolean_type.cast(paypal_params[:enabled_on_invoices]) : paypal_provider.enabled_on_invoices?,
        client_id: paypal_params[:client_id].to_s.strip,
        environment: paypal_params[:environment].presence || paypal_provider.paypal_environment
      }
    end

    # Secret fields are write-only: an empty string keeps the existing encrypted value.
    def assign_razorpay_secrets_if_present
      key_secret = razorpay_params[:key_secret].to_s.strip
      webhook_secret = razorpay_params[:webhook_secret].to_s.strip

      razorpay_provider.key_secret = key_secret if key_secret.present?
      razorpay_provider.webhook_secret = webhook_secret if webhook_secret.present?
      payroll_api_key = razorpay_params[:payroll_api_key].to_s.strip
      razorpay_provider.payroll_api_key = payroll_api_key if payroll_api_key.present?
    end

    def boolean_type
      @_boolean_type ||= ActiveModel::Type::Boolean.new
    end

    def razorpay_sms_notifications_allowed?
      current_company.country == "IN" && current_company.pro_access?
    end

    def save_stripe_settings
      PaymentProviders::CreateStripeProviderService.process(current_company)
    end

    def stripe_connect_error_message(error)
      if error.message.to_s.include?("signed up for Connect")
        I18n.t("errors.stripe.connect_not_enabled")
      else
        I18n.t("errors.stripe.generic", message: error.message.to_s)
      end
    end
end
