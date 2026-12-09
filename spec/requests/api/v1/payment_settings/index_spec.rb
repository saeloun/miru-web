# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::PaymentSettings#index", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, current_workspace_id: company.id) }

  context "when user is an admin" do
    before do
      create(:employment, company:, user:)
      user.add_role :admin, company
      sign_in user
    end

    it "returns connected providers" do
      send_request :get, api_v1_payments_settings_path, headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
      expect(json_response["providers"]).to have_key("stripe")
      expect(json_response["providers"]).to have_key("upi")
      expect(json_response["providers"]).to have_key("razorpay")
      expect(json_response["providers"]).to have_key("quickbooks")
      expect(json_response["providers"]["stripe"]).to have_key("connected")
      expect(json_response["providers"]["stripe"]["connected"]).to be(false)
      expect(json_response["providers"]["stripe"]["enabled"]).to be(false)
      expect(json_response["providers"]["upi"]["connected"]).to be(false)
      expect(json_response["providers"]["razorpay"]["connected"]).to be(false)
      expect(json_response["providers"]["quickbooks"]["connected"]).to be(false)
    end

    it "updates UPI payment settings" do
      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            upi_id: "saeloun@upi",
            payee_name: "Saeloun",
            merchant_category_code: "",
            connected: false,
            accepted_payment_methods: ["card"]
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      upi = json_response["providers"]["upi"]
      expect(upi["connected"]).to be(true)
      expect(upi["enabled"]).to be(true)
      expect(upi["upiId"]).to eq("saeloun@upi")
      expect(upi["paymentLink"]).to include("upi://pay?")
      expect(upi["qrCodeSvg"]).to include("<svg")
      expect(upi["qrCodeDataUri"]).to start_with("data:image/svg+xml;base64,")

      provider = company.payments_providers.find_by!(name: PaymentsProvider::UPI_PROVIDER)
      expect(provider.connected).to be(true)
      expect(provider.accepted_payment_methods).to eq(["upi"])
    end

    it "saves a disabled UPI provider without forcing it back on when a UPI ID exists" do
      create(
        :payments_provider,
        company:,
        name: PaymentsProvider::UPI_PROVIDER,
        connected: true,
        enabled: true,
        accepted_payment_methods: ["upi"],
        settings: {
          upi_id: "saeloun@upi",
          payee_name: "Saeloun",
          enabled_on_invoices: true
        }
      )

      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: false,
            enabled_on_invoices: true,
            upi_id: "saeloun@upi",
            payee_name: "Saeloun"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      upi = json_response["providers"]["upi"]
      expect(upi["connected"]).to be(true)
      expect(upi["enabled"]).to be(false)

      provider = company.payments_providers.find_by!(name: PaymentsProvider::UPI_PROVIDER)
      expect(provider.connected).to be(true)
      expect(provider.enabled).to be(false)
    end

    it "clears and disconnects UPI when the UPI ID is blank" do
      create(
        :payments_provider,
        company:,
        name: PaymentsProvider::UPI_PROVIDER,
        connected: true,
        enabled: true,
        accepted_payment_methods: ["upi"],
        settings: {
          upi_id: "saeloun@upi",
          payee_name: "Saeloun",
          enabled_on_invoices: true
        }
      )

      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            upi_id: "",
            payee_name: "Saeloun"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      upi = json_response["providers"]["upi"]
      expect(upi["connected"]).to be(false)
      expect(upi["enabled"]).to be(false)
      expect(upi["upiId"]).to eq("")
      expect(upi["qrCodeDataUri"]).to be_nil

      provider = company.payments_providers.find_by!(name: PaymentsProvider::UPI_PROVIDER)
      expect(provider.connected).to be(false)
      expect(provider.enabled).to be(false)
      expect(provider.upi_id).to eq("")
    end

    it "updates Razorpay payment settings without exposing the key secret" do
      patch(
        "/api/v1/payments/settings/razorpay",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            key_id: "rzp_test_123",
            key_secret: "secret",
            webhook_secret: "webhook_secret",
            linked_account_id: "acc_test_123",
            platform_fee_percent: "5",
            route_transfers_enabled: true,
            sms_notifications_enabled: true,
            payouts_enabled: true,
            payout_account_number: "7878780080316316",
            payout_upi_id: "vendor@upi",
            payout_purpose: "payout",
            payout_queue_if_low_balance: true
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      razorpay = json_response["providers"]["razorpay"]
      expect(razorpay["connected"]).to be(true)
      expect(razorpay["enabled"]).to be(true)
      expect(razorpay["keyId"]).to eq("rzp_test_123")
      expect(razorpay["keySecretConfigured"]).to be(true)
      expect(razorpay["webhookSecretConfigured"]).to be(true)
      expect(razorpay).not_to have_key("keySecret")
      expect(razorpay["linkedAccountId"]).to eq("acc_test_123")
      expect(razorpay["platformFeePercent"]).to eq("5.0")
      expect(razorpay["routeTransfersEnabled"]).to be(true)
      expect(razorpay["smsNotificationsAvailable"]).to be(false)
      expect(razorpay["smsNotificationsEnabled"]).to be(false)
      expect(razorpay["payoutsEnabled"]).to be(true)
      expect(razorpay["payoutAccountNumber"]).to eq("7878780080316316")
      expect(razorpay["payoutUpiId"]).to eq("vendor@upi")
      expect(razorpay["payoutPurpose"]).to eq("payout")
      expect(razorpay["payoutQueueIfLowBalance"]).to be(true)

      provider = company.payments_providers.find_by!(name: PaymentsProvider::RAZORPAY_PROVIDER)
      expect(provider.accepted_payment_methods).to eq(["razorpay"])
      expect(provider.sms_notifications_enabled?).to be(false)
      expect(provider.key_secret).to eq("secret")
      expect(provider.webhook_secret).to eq("webhook_secret")
      expect(provider.settings["key_secret"]).to be_nil
      expect(provider.settings["webhook_secret"]).to be_nil
      expect(provider.settings["key_secret_ciphertext"]).to be_present
      expect(provider.settings["webhook_secret_ciphertext"]).to be_present
    end

    context "with an unresolved Razorpay salary payout" do
      include_context "approved mercury consultant payroll"

      around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

      it "preserves the funding source until the original submission is recovered" do
        ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
          hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
          change_reason: "Synthetic India terms")
        configure_synthetic_pto_policy
        record_synthetic_pto_treatment
        revision = approve_revision
        account_number = "2323230003049615"
        provider = create(:payments_provider, company:, name: "razorpay", enabled: true, connected: true,
          settings: { key_id: "rzp_test_salary", key_secret: "synthetic", payout_account_number: account_number })
        allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
        client = instance_double(PaymentProviders::RazorpayClient)
        allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
        allow(client).to receive(:validate_bank_account).and_return({ "id" => "fav_synthetic", "entity" => "fund_account.validation",
          "status" => "completed", "validation_results" => { "account_status" => "active", "registered_name" => "Synthetic Consultant" },
          "fund_account" => { "id" => "fa_synthetic" } })
        allow(client).to receive(:create_bank_payout).and_raise(PaymentProviders::RazorpayClient::Error, "Synthetic response lost")
        service = Payroll::RazorpaySalary.new(run)
        payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
        arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
        expect(service.submit!(**arguments)).to be_submission_unknown

        patch_razorpay_source(account_number: "999999999999", key_id: provider.key_id)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to include("code" => "razorpay_payout_recovery_required",
          "errors" => "Reconcile the outstanding salary payout before changing the RazorpayX funding account or mode")
        expect(provider.reload.payout_account_number).to eq(account_number)
        patch_razorpay_source(account_number:, key_id: "rzp_live_other")
        expect(response).to have_http_status(:unprocessable_content)
        expect(provider.reload.key_id).to eq("rzp_test_salary")

        patch_razorpay_source(account_number:, key_id: "rzp_test_rotated", enabled: false)
        expect(response).to have_http_status(:ok)
        expect(provider.reload).to have_attributes(key_id: "rzp_test_rotated", enabled: false)
        allow(client).to receive(:find_bank_payouts).with(reference_id: payout.idempotency_key, fund_account_id: "fa_synthetic")
          .and_return({ "entity" => "collection", "count" => 1, "items" => [{ "id" => "pout_synthetic", "entity" => "payout",
            "status" => "processing", "amount" => payout.amount_minor, "currency" => "INR", "mode" => "NEFT", "purpose" => "salary",
            "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic" }] })
        expect(service.refresh!(**arguments)).to have_attributes(razorpay_payout_id: "pout_synthetic", payout_status: "processing")
        expect(client).to have_received(:create_bank_payout).once

        patch_razorpay_source(account_number: "999999999999", key_id: "rzp_test_rotated", enabled: false)
        expect(response).to have_http_status(:ok)
      end

      def patch_razorpay_source(account_number:, key_id:, enabled: true)
        patch "/api/v1/payments/settings/razorpay", headers: auth_headers(user),
          params: { provider: { enabled:, key_id:, payout_account_number: account_number } }
      end
    end

    it "stores the RazorpayX Payroll API id and key without returning the key" do
      patch(
        "/api/v1/payments/settings/razorpay",
        params: {
          provider: {
            enabled: false,
            payroll_api_id: "2631",
            payroll_api_key: "synthetic-payroll-key"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      razorpay = json_response["providers"]["razorpay"]
      expect(razorpay["payrollApiId"]).to eq("2631")
      expect(razorpay["payrollApiKeyConfigured"]).to be(true)
      expect(razorpay).not_to have_key("payrollApiKey")
      expect(response.body).not_to include("synthetic-payroll-key")

      provider = company.payments_providers.find_by!(name: PaymentsProvider::RAZORPAY_PROVIDER)
      expect(provider.payroll_api_id).to eq("2631")
      expect(provider.payroll_api_key).to eq("synthetic-payroll-key")
      expect(provider.payroll_api_configured?).to be(true)
      expect(provider.settings).not_to have_key("payroll_api_key")
      expect(provider.settings["payroll_api_key_ciphertext"]).to be_present

      patch(
        "/api/v1/payments/settings/razorpay",
        params: { provider: { enabled: false, payroll_api_id: "2631", payroll_api_key: "" } },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      expect(provider.reload.payroll_api_key).to eq("synthetic-payroll-key")
    end

    it "rejects a RazorpayX Payroll API id that is not a positive integer" do
      patch(
        "/api/v1/payments/settings/razorpay",
        params: { provider: { enabled: false, payroll_api_id: "rxp-2631", payroll_api_key: "synthetic-payroll-key" } },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(422)
      expect(company.payments_providers.find_by(name: PaymentsProvider::RAZORPAY_PROVIDER)&.payroll_api_key).not_to eq("synthetic-payroll-key")
    end

    it "preserves existing Razorpay settings on a Payroll-credentials-only update and protects open contractor payments" do
      provider = create(
        :payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
        settings: { key_id: "rzp_test_existing", key_secret: "secret_existing", payout_account_number: "2323230003049615" }
      )

      patch(
        "/api/v1/payments/settings/razorpay",
        params: { provider: { payroll_api_id: "2631", payroll_api_key: "synthetic-payroll-key" } },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      expect(provider.reload).to have_attributes(
        enabled: true,
        connected: true,
        key_id: "rzp_test_existing",
        payout_account_number: "2323230003049615",
        payroll_api_id: "2631"
      )
      expect(provider.razorpay_configured?).to be(true)

      consultant_user = create(:user, current_workspace: company, email: "open-contractor@example.com")
      employment = create(:employment, company:, user: consultant_user, resigned_at: nil)
      PayrollContractorPayment.create!(
        company:, employment:, created_by: user, provider_payment_id: 13908, amount_minor: 100_000, tax_minor: 0,
        purpose: "professional-services", execute_on: Date.new(2026, 12, 20), reference_token: "miru-open-1", status: "pending"
      )

      patch(
        "/api/v1/payments/settings/razorpay",
        params: { provider: { payroll_api_id: "9999" } },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(provider.reload.payroll_api_id).to eq("2631")
    end

    context "when the workspace has Indian pro access" do
      let(:company) { create(:india_company, plan_tier: "paid") }

      it "allows Razorpay SMS payment link notifications" do
        patch(
          "/api/v1/payments/settings/razorpay",
          params: {
            provider: {
              enabled: true,
              enabled_on_invoices: true,
              key_id: "rzp_test_123",
              key_secret: "secret",
              sms_notifications_enabled: true
            }
          },
          headers: auth_headers(user)
        )

        expect(response).to have_http_status(:ok)
        razorpay = json_response["providers"]["razorpay"]
        expect(razorpay["smsNotificationsAvailable"]).to be(true)
        expect(razorpay["smsNotificationsEnabled"]).to be(true)
      end
    end

    it "keeps existing encrypted Razorpay secrets when secret fields are blank" do
      provider = build(
        :payments_provider,
        company:,
        name: PaymentsProvider::RAZORPAY_PROVIDER,
        connected: true,
        enabled: true,
        settings: { key_id: "rzp_test_existing", enabled_on_invoices: true }
      )
      provider.key_secret = "existing_secret"
      provider.webhook_secret = "existing_webhook_secret"
      provider.save!
      existing_key_ciphertext = provider.settings["key_secret_ciphertext"]
      existing_webhook_ciphertext = provider.settings["webhook_secret_ciphertext"]

      patch(
        "/api/v1/payments/settings/razorpay",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            key_id: "rzp_test_existing",
            key_secret: "",
            webhook_secret: ""
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:ok)
      provider.reload
      expect(provider.key_secret).to eq("existing_secret")
      expect(provider.webhook_secret).to eq("existing_webhook_secret")
      expect(provider.settings["key_secret_ciphertext"]).to eq(existing_key_ciphertext)
      expect(provider.settings["webhook_secret_ciphertext"]).to eq(existing_webhook_ciphertext)
    end

    it "rejects invalid UPI IDs" do
      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            upi_id: "not-a-upi-id"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response["errors"]).to have_key("upi_id")
    end

    it "rejects email addresses as UPI IDs" do
      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            upi_id: "syeda.sanaharmain@gmail.com"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response["errors"]).to have_key("upi_id")
    end

    it "rejects invalid Razorpay payout and route settings" do
      patch(
        "/api/v1/payments/settings/razorpay",
        params: {
          provider: {
            enabled: true,
            enabled_on_invoices: true,
            key_id: "rzp_test_123",
            key_secret: "secret",
            platform_fee_percent: "31",
            route_transfers_enabled: true,
            linked_account_id: "",
            payouts_enabled: true,
            payout_account_number: "7878780080316316",
            payout_upi_id: "bad-upi",
            payout_purpose: "payout"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response["errors"]).to have_key("platform_fee_percent")
      expect(json_response["errors"]).to have_key("linked_account_id")
      expect(json_response["errors"]).to have_key("payout_upi_id")
    end
  end

  context "when user is an employee" do
    before do
      create(:employment, company:, user:)
      user.add_role :employee, company
      sign_in user
    end

    it "is not be permitted to view payment settings" do
      send_request :get, api_v1_payments_settings_path, headers: auth_headers(user)
      expect(response).to have_http_status(:forbidden)
    end

    it "is not permitted to update UPI payment settings" do
      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            upi_id: "saeloun@upi"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:forbidden)
      expect(company.payments_providers.find_by(name: PaymentsProvider::UPI_PROVIDER)).to be_nil
    end

    it "is not permitted to update Razorpay payout settings" do
      patch(
        "/api/v1/payments/settings/razorpay",
        params: {
          provider: {
            enabled: true,
            key_id: "rzp_test_123",
            key_secret: "secret",
            payouts_enabled: true,
            payout_account_number: "7878780080316316",
            payout_upi_id: "vendor@upi"
          }
        },
        headers: auth_headers(user)
      )

      expect(response).to have_http_status(:forbidden)
      expect(company.payments_providers.find_by(name: PaymentsProvider::RAZORPAY_PROVIDER)).to be_nil
    end
  end

  context "when user is a book keeper" do
    before do
      create(:employment, company:, user:)
      user.add_role :book_keeper, company
      sign_in user
    end

    it "is not be permitted to view payment settings" do
      send_request :get, api_v1_payments_settings_path, headers: auth_headers(user)
      expect(response).to have_http_status(:forbidden)
    end
  end

  context "when unauthenticated" do
    it "is not be permitted to view payment settings" do
      send_request :get, api_v1_payments_settings_path
      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq(I18n.t("devise.failure.unauthenticated"))
    end

    it "is not permitted to update UPI payment settings" do
      patch(
        "/api/v1/payments/settings/upi",
        params: {
          provider: {
            enabled: true,
            upi_id: "saeloun@upi"
          }
        }
      )

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq(I18n.t("devise.failure.unauthenticated"))
    end
  end
end
