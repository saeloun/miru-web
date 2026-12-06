# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury ACH correction API", type: :request do
  include_context "approved mercury USD consultant payroll"

  it "lets only an owner release an unsubmitted recipient binding and link a different recipient without changing the bank profile", :ach_release do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    stub_ach_recipient
    payment = Payroll::MercuryUsdPayment.new(run)
    payout = payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    original = payout.attributes.except("released_at", "updated_at")
    release_path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments/#{payout.id}/release"
    payments_path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments"
    WebMock.reset_executed_requests!

    sign_in accounts
    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(403)
    get payments_path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_release")).to be(false)

    sign_in owner
    get payments_path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_release")).to be(true)
    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(200)
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout")).to be_nil
    expect(payout.reload.released_at).to be_present
    expect(payout.attributes.except("released_at", "updated_at")).to eq(original)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made

    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(422)
    expect(json_response.fetch("codes")).to eq(["payout_not_releasable"])

    replacement_id = SecureRandom.uuid
    stub_request(:get, "#{mercury_base}/recipient/#{replacement_id}").to_return(mercury_json(ach_recipient.merge("id" => replacement_id)))
    post payments_path, params: { company_id: company.id, employment_id: employment.id, recipient_id: replacement_id }, as: :json
    expect(response).to have_http_status(201)
    replacement = PayrollMercuryUsdPayout.open.sole
    expect(replacement).to have_attributes(payroll_revision: revision, mercury_recipient_id: replacement_id, bank_details_digest: payout.bank_details_digest)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end
end
