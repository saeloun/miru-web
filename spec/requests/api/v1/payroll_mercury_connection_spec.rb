# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury ACH funding settings", type: :request do
  include_context "approved mercury USD consultant payroll"

  let(:payment) { Payroll::MercuryUsdPayment.new(run) }
  let(:connection) { PayrollMercuryConnection.find_by!(company:) }
  let(:replacement_account_id) { "55555555-5555-4555-8555-555555555555" }
  let(:payout) do
    approve_usd_revision
    stub_ach_recipient
    payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
  end

  before { sign_in owner }

  def save_connection(**attributes)
    patch "/api/v1/payroll_mercury_connection", params: { company_id: company.id, payroll_mercury_connection: attributes }, as: :json
  end

  it "keeps the original source after an interrupted ACH dispatch has released its session lock" do
    request = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_timeout
    expect { payment.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict, /Confirm the request in Mercury/)
    expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: Time.current, provider_request_id: nil)
    original_version = connection.credential_version

    [{ source_account_id: replacement_account_id }, { environment: "live" }].each do |attributes|
      save_connection(**attributes)
      expect(response).to have_http_status(:conflict)
      expect(json_response.fetch("errors")).to include("Resolve the ACH payout")
      expect(connection.reload).to have_attributes(environment: "sandbox", source_account_id: account_id,
        credential_version: original_version, read_verified?: true)
    end
    expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: Time.current, released_at: nil, provider_request_id: nil)
    expect(request).to have_been_requested.once
  end

  it "lets the owner replace and verify credentials for the original source while the payout is held" do
    payout.update!(submitted_by: owner)
    save_connection(api_token: "synthetic-recovery-token")
    expect(response).to have_http_status(:ok)
    expect(connection.reload).not_to be_read_verified

    post "/api/v1/payroll_mercury_connection/verify", params: { company_id: company.id }, as: :json

    expect(response).to have_http_status(:ok)
    expect(connection.reload).to have_attributes(environment: "sandbox", source_account_id: account_id, read_verified?: true)
    expect(payout.reload).to have_attributes(submitted_by: owner, provider_request_id: nil, released_at: nil)
    expect(a_request(:post, /request-send-money/)).not_to have_been_made
  end

  it "keeps the source for an accepted request and for provider credit that still needs PTO reconciliation" do
    payout.update!(provider_request_id: request_id, request_status: "pendingApproval", payout_status: "pending_approval")
    save_connection(source_account_id: replacement_account_id)
    expect(response).to have_http_status(:conflict)

    payout.update!(payout_status: "sent", request_status: "approved", transaction_status: "sent",
      provider_transaction_id: mercury_transaction.fetch("id"), settled_at: Time.current, pto_reconciliation_required: true)
    save_connection(source_account_id: replacement_account_id)
    expect(response).to have_http_status(:conflict)
    expect(connection.reload.source_account_id).to eq(account_id)
  end

  it "allows changing sources when an open payout is linked but never submitted" do
    expect(payout).to have_attributes(payout_status: "unsent", submitted_at: nil, submitted_by_id: nil, provider_request_id: nil)
    save_connection(source_account_id: replacement_account_id)
    expect(response).to have_http_status(:ok)
    expect(connection.reload.source_account_id).to eq(replacement_account_id)
  end

  it "preserves the source for a legacy unmarked payout with an unknown submission outcome" do
    payout.update!(idempotency_key: "legacy-ach-claim")
    expect(payment.review.fetch(:lines).sole.dig("payout", "payout_status")).to eq("submission_uncertain")

    [{ source_account_id: replacement_account_id }, { environment: "live" }].each do |attributes|
      save_connection(**attributes)

      expect(response).to have_http_status(:conflict)
      expect(connection.reload).to have_attributes(environment: "sandbox", source_account_id: account_id, read_verified?: true)
    end
    expect(payout.reload).to have_attributes(payout_status: "unsent", released_at: nil, provider_request_id: nil)
    expect(a_request(:post, /request-send-money/)).not_to have_been_made
  end

  it "allows changing sources after credit and PTO have settled" do
    payout.update!(submitted_by: owner, submitted_at: Time.current, provider_request_id: request_id, request_status: "approved",
      payout_status: "sent", transaction_status: "sent", provider_transaction_id: mercury_transaction.fetch("id"), settled_at: Time.current)
    expect(payout).to be_settled

    save_connection(source_account_id: replacement_account_id)

    expect(response).to have_http_status(:ok)
    expect(connection.reload.source_account_id).to eq(replacement_account_id)
    expect(payout.reload).to be_settled
  end

  it "holds a cancelled request until Mercury provides a definitive transaction status" do
    payout.update!(submitted_by: owner, submitted_at: Time.current, provider_request_id: request_id, request_status: "pendingApproval",
      payout_status: "pending_approval")
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "status" => "cancelled")
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))
    transactions_url = %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}
    stub_request(:get, transactions_url).to_timeout
    expect { payment.refresh!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict, /response was unclear/)
    expect(payout.reload).to have_attributes(payout_status: "cancelled", provider_transaction_id: nil)
    save_connection(source_account_id: replacement_account_id)
    expect(response).to have_http_status(:conflict)

    transaction = mercury_transaction("status" => "cancelled", "amount" => -5_000)
    stub_request(:get, transactions_url).to_return(mercury_json({ "transactions" => [transaction], "total" => 1 }))
    expect(payment.refresh!(actor: owner, payout_id: payout.id)).to have_attributes(transaction_status: "cancelled",
      provider_transaction_id: transaction.fetch("id"))

    save_connection(source_account_id: replacement_account_id)

    expect(response).to have_http_status(:ok)
    expect(connection.reload.source_account_id).to eq(replacement_account_id)
  end

  it "allows restoring the original funding source for a previously displaced claim" do
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    connection.update!(source_account_id: replacement_account_id)

    save_connection(source_account_id: account_id)

    expect(response).to have_http_status(:ok)
    expect(connection.reload.source_account_id).to eq(account_id)
    expect(payout.reload).to have_attributes(submitted_by: owner, source_account_id: account_id)
  end
end
