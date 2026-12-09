# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury live ACH funding settings", type: :request do
  include_context "approved mercury USD consultant payroll"

  let(:mercury_base) { "https://api.mercury.com/api/v1" }
  let(:token) { "secret-token:synthetic-live-original" }
  let(:replacement_token) { "secret-token:synthetic-replacement" }
  let(:replacement_id) { "66666666-6666-4666-8666-666666666666" }
  let(:payment) { Payroll::MercuryUsdPayment.new(run) }
  let(:connection) { PayrollMercuryConnection.find_by!(company:) }
  let(:settings_path) { "/api/v1/payroll_mercury_connection" }
  let(:original_transaction_path) { %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions} }
  let(:request_amount) { 4_970.24 }

  def verified_connection
    stub_mercury_reads
    Payroll::MercurySetup.new(company).save!(actor: owner, attributes: { api_token: token, environment: "live",
      source_account_id: account_id, expected_legal_business_name: legal_name })
    Payroll::MercurySetup.new(company).verify!(actor: owner)
  end

  def settle_synthetic_live_ach
    record_synthetic_pto_treatment(unpaid_hours: "1")
    approve_usd_revision
    stub_ach_recipient
    payout = payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    pay_request = mercury_request("paymentMethod" => "ach", "amount" => request_amount)
    submit = stub_mercury_write(mercury_json(pay_request))
    allow(ENV).to receive(:[]).with(Payroll::MercuryWrites::SWITCH).and_return("live")
    live_switch = Payroll::MercuryUsdPayment::LIVE_WRITES_SWITCH
    allow(ENV).to receive(:[]).with(live_switch).and_return(nil)
    expect { payment.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked, /mercury_writes_disabled/)
    expect(submit).not_to have_been_requested

    allow(ENV).to receive(:[]).with(live_switch).and_return("1")
    payment.submit!(actor: owner, payout_id: payout.id)
    expect(submit).to have_been_requested.once
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(pay_request.merge("status" => "approved")))
    stub_request(:get, original_transaction_path).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -request_amount)] }))
    payment.refresh!(actor: owner, payout_id: payout.id)
    expect(payout.reload).to be_settled
    allow(ENV).to receive(:[]).with(live_switch).and_return(nil)
    payout
  end

  def save_settings(**attributes)
    patch settings_path, params: { company_id: company.id, payroll_mercury_connection: attributes }, as: :json
  end

  %w[sandbox live].each do |replacement_environment|
    it "rejects a #{replacement_environment} settings switch that would strand a settled live ACH" do
      sign_in owner
      payout = settle_synthetic_live_ach
      original_version = connection.credential_version
      target_account = replacement_environment == "live" ? replacement_id : account_id
      save_settings(environment: replacement_environment, source_account_id: target_account, api_token: replacement_token)

      expect(response.status).to eq(409)
      identity = connection.reload.attributes.values_at("environment", "source_account_id", "credential_version")
      expect(identity).to eq(["live", account_id, original_version])
      expect(connection).to be_read_verified

      WebMock.reset_executed_requests!
      reversal = stub_request(:get, original_transaction_path).with(headers: { "Authorization" => "Bearer #{token}" })
        .to_return(mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => "reversed", "amount" => -request_amount)] }))
      payment.refresh!(actor: owner, payout_id: payout.id)

      expect(reversal).to have_been_requested.once
      expect(payout.reload.attributes.values_at("payout_status", "transaction_status")).to eq(%w[reversed reversed])
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("returned_review")
    end
  end

  it "permits live credential rotation for the original environment and source account" do
    sign_in owner
    settle_synthetic_live_ach
    original_version = connection.credential_version
    save_settings(api_token: replacement_token)

    expect(response.status).to eq(200)
    identity = connection.reload.attributes.values_at("environment", "source_account_id", "credential_version")
    expect(identity).to eq(["live", account_id, original_version + 1])
    expect(connection).not_to be_read_verified
  end
end
