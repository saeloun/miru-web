# frozen_string_literal: true

# == Schema Information
#
# Table name: payments_providers
#
#  id                       :bigint           not null, primary key
#  accepted_payment_methods :string           default([]), is an Array
#  connected                :boolean          default(FALSE)
#  enabled                  :boolean          default(FALSE)
#  name                     :string           not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  company_id               :bigint           not null
#
# Indexes
#
#  index_payments_providers_on_company_id           (company_id)
#  index_payments_providers_on_connected            (connected)
#  index_payments_providers_on_enabled              (enabled)
#  index_payments_providers_on_name_and_company_id  (name,company_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (company_id => companies.id)
#
require "rails_helper"

RSpec.describe PaymentsProvider, type: :model do
  subject { build(:payments_provider) }

  describe "provider credential encryption key" do
    let(:source_key) { "synthetic-original-provider-key-" + ("s" * 64) }
    let(:rotated_key) { "synthetic-session-key-" + ("r" * 64) }
    let(:secrets) do
      %w[key_secret webhook_secret client_secret razorpay_oauth_credentials payroll_api_key].index_with { |name| "synthetic-#{name}" }
    end
    let(:legacy_encryptor) do
      key = Rails.application.key_generator(source_key).generate_key("payments_provider_key_secret", 32)
      ActiveSupport::MessageEncryptor.new(key)
    end
    let(:provider) do
      settings = secrets.to_h { |name, value| ["#{name}_ciphertext", legacy_encryptor.encrypt_and_sign(value)] }
      described_class.new(settings:)
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("PROVIDER_CREDENTIALS_ENCRYPTION_SECRET").and_return(nil)
      allow(Rails.application).to receive(:secret_key_base).and_return(source_key)
    end

    it "keeps legacy ciphertext readable without an explicit provider key" do
      secrets.each { |name, value| expect(provider.public_send(name)).to eq(value) }
    end

    it "reads legacy ciphertext after only the session key changes when the original provider key is pinned" do
      ciphertext = provider.settings.deep_dup
      allow(ENV).to receive(:[]).with("PROVIDER_CREDENTIALS_ENCRYPTION_SECRET").and_return(source_key)
      allow(Rails.application).to receive(:secret_key_base).and_return(rotated_key)

      secrets.each { |name, value| expect(provider.public_send(name)).to eq(value) }
      expect(provider.settings).to eq(ciphertext)
      secrets.each do |name, value|
        provider.public_send("#{name}=", value)
        expect(legacy_encryptor.decrypt_and_verify(provider.settings.fetch("#{name}_ciphertext"))).to eq(value)
      end
    end

    it "fails closed after a session key change without a pinned provider key" do
      provider
      allow(Rails.application).to receive(:secret_key_base).and_return(rotated_key)

      secrets.each_key { |name| expect(provider.public_send(name)).to be_nil }
    end

    it "fails closed with an incorrect explicit provider key" do
      allow(ENV).to receive(:[]).with("PROVIDER_CREDENTIALS_ENCRYPTION_SECRET").and_return(rotated_key)
      provider.settings.merge!(secrets)
      expect(Rails.logger).to receive(:warn).with("PaymentsProvider credential decryption failed").exactly(secrets.size).times

      secrets.each_key { |name| expect(provider.public_send(name)).to be_nil }
    end
  end

  describe "Validations" do
    describe "uniqueness" do
      it { is_expected.to validate_uniqueness_of(:name).scoped_to(:company_id) }
    end

    describe "inclusion" do
      it { is_expected.to validate_inclusion_of(:name).in_array(%w(stripe upi razorpay paypal)) }
    end

    context "when UPI is configured" do
      subject(:provider) do
        build(
          :payments_provider,
          name: PaymentsProvider::UPI_PROVIDER,
          enabled: true,
          settings: { upi_id: upi_id }
        )
      end

      context "with a valid UPI ID" do
        let(:upi_id) { "saeloun@upi" }

        it { is_expected.to be_valid }
      end

      context "with an email address" do
        let(:upi_id) { "syeda.sanaharmain@gmail.com" }

        it "rejects it as an invalid UPI ID" do
          expect(provider).not_to be_valid
          expect(provider.errors[:upi_id]).to be_present
        end
      end
    end

    context "when Razorpay is enabled" do
      subject(:provider) do
        build(:payments_provider, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true)
      end

      it "requires API credentials" do
        expect(provider).not_to be_valid
        expect(provider.errors[:base]).to include("Razorpay key id and key secret are required")
      end

      it "requires a linked account when Route transfers are enabled" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"
        provider.route_transfers_enabled = true

        expect(provider).not_to be_valid
        expect(provider.errors[:linked_account_id]).to be_present
      end

      it "defaults the platform fee to 5%" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"

        expect(provider).to be_valid
        expect(provider.platform_fee_percent).to eq("5.0")
        expect(provider.payout_purpose).to eq("payout")
      end

      it "rejects invalid platform fees" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"
        provider.platform_fee_percent = "invalid"

        expect(provider).not_to be_valid
        expect(provider.errors[:platform_fee_percent]).to be_present
      end

      it "encrypts API and webhook secrets" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"
        provider.webhook_secret = "webhook_secret"

        expect(provider).to be_valid
        expect(provider.settings["key_secret"]).to be_nil
        expect(provider.settings["webhook_secret"]).to be_nil
        expect(provider.settings["key_secret_ciphertext"]).to be_present
        expect(provider.settings["webhook_secret_ciphertext"]).to be_present
      end

      it "keeps encrypted secrets when blank values are assigned" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"
        provider.webhook_secret = "webhook_secret"
        key_secret_ciphertext = provider.settings["key_secret_ciphertext"]
        webhook_secret_ciphertext = provider.settings["webhook_secret_ciphertext"]

        provider.key_secret = ""
        provider.webhook_secret = nil

        expect(provider.key_secret).to eq("secret")
        expect(provider.webhook_secret).to eq("webhook_secret")
        expect(provider.settings["key_secret_ciphertext"]).to eq(key_secret_ciphertext)
        expect(provider.settings["webhook_secret_ciphertext"]).to eq(webhook_secret_ciphertext)
      end

      it "requires RazorpayX account and UPI ID when UPI payouts are enabled" do
        provider.key_id = "rzp_test_123"
        provider.key_secret = "secret"
        provider.payouts_enabled = true

        expect(provider).not_to be_valid
        expect(provider.errors[:payout_account_number]).to be_present
        expect(provider.errors[:payout_upi_id]).to be_present
      end
    end
  end

  describe "PayPal" do
    subject(:provider) do
      build(
        :payments_provider,
        name: PaymentsProvider::PAYPAL_PROVIDER,
        enabled: enabled,
        connected: connected,
        settings: { client_id: client_id, environment: "sandbox" }
      )
    end

    let(:enabled) { false }
    let(:connected) { false }
    let(:client_id) { "AZ-client-id" }

    it "stores the client secret encrypted and reads it back" do
      provider.client_secret = "shh"

      expect(provider.settings["client_secret"]).to be_nil
      expect(provider.settings["client_secret_ciphertext"]).to be_present
      expect(provider.client_secret).to eq("shh")
      expect(provider.paypal_configured?).to be(true)
    end

    it "keeps the stored secret when assigned a blank value" do
      provider.client_secret = "shh"
      provider.client_secret = ""

      expect(provider.client_secret).to eq("shh")
    end

    it "defaults the environment to live" do
      provider.settings.delete("environment")

      expect(provider.paypal_environment).to eq("live")
      expect(provider.paypal_sandbox?).to be(false)
    end

    it "rejects unknown environments" do
      provider.environment = "staging"

      expect(provider).not_to be_valid
      expect(provider.errors[:environment]).to be_present
    end

    context "when enabled without verified credentials" do
      let(:enabled) { true }

      it "is invalid" do
        provider.client_secret = "shh"

        expect(provider).not_to be_valid
        expect(provider.errors[:base]).to include("Connect PayPal before enabling it")
      end
    end

    context "when enabled and connected" do
      let(:enabled) { true }
      let(:connected) { true }

      it "is valid" do
        provider.client_secret = "shh"

        expect(provider).to be_valid
      end
    end
  end

  describe "#paypal_ready_for_invoices?" do
    subject(:provider) do
      build(
        :payments_provider,
        name: PaymentsProvider::PAYPAL_PROVIDER,
        enabled: true,
        connected: true,
        settings: { client_id: "client-id", environment: "live", webhook_id: "WH-1", enabled_on_invoices: true }
      ).tap { |record| record.client_secret = "shh" }
    end

    it "is ready when the provider is connected, enabled, registered and the currency is supported" do
      expect(provider.paypal_ready_for_invoices?("USD")).to be(true)
    end

    it "is not ready without a registered webhook, since captures could not be reconciled" do
      provider.settings.delete("webhook_id")

      expect(provider.paypal_ready_for_invoices?("USD")).to be(false)
    end

    it "is not ready for an unsupported currency" do
      expect(provider.paypal_ready_for_invoices?("INR")).to be(false)
    end

    it "is not ready for a fractional amount in a currency PayPal charges in whole units" do
      expect(provider.paypal_ready_for_invoices?("JPY", BigDecimal("250.25"))).to be(false)
      expect(provider.paypal_ready_for_invoices?("JPY", BigDecimal("250.00"))).to be(true)
      expect(provider.paypal_ready_for_invoices?("USD", BigDecimal("250.25"))).to be(true)
    end

    it "is not ready when the merchant switched it off for invoices" do
      provider.enabled_on_invoices = false

      expect(provider.paypal_ready_for_invoices?("USD")).to be(false)
    end
  end

  describe ".paypal_currency_supported?" do
    it "accepts PayPal currencies case-insensitively" do
      expect(described_class.paypal_currency_supported?("usd")).to be(true)
      expect(described_class.paypal_currency_supported?("EUR")).to be(true)
    end

    it "rejects unsupported currencies" do
      expect(described_class.paypal_currency_supported?("INR")).to be(false)
      expect(described_class.paypal_currency_supported?(nil)).to be(false)
    end
  end

  describe "Associations" do
    describe "belongs_to" do
      it { is_expected.to belong_to(:company) }
    end
  end
end
