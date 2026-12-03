# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryUsdPayment do
  include_context "approved mercury consultant payroll"

  let(:run) do
    PayrollRun.create!(company:, period: Date.new(2026, 11, 1), currency: "USD",
      accounts_reviewer: accounts, final_reviewer: owner)
  end
  let(:cutoff) { Date.current.iso8601 }
  let(:us_bank) do
    { "bank_account_name" => "Synthetic Consultant", "bank_account_number" => "1234567890",
      "bank_routing_number" => "021000021", "bank_account_type" => "checking",
      "bank_account_currency" => "USD", "bank_country" => "US" }
  end
  let(:service) { described_class.new(run) }

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    employment.update!(joined_at: Date.new(2020, 1, 1))
    ConsultantCompensation.where(employment:).delete_all
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 5_000,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "us_mercury", legal_entity_name: legal_name,
      change_reason: "USD ACH terms")
    employment.employee_record.update!(private_details: us_bank)
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment
    verified_connection
  end

  def approve_usd_revision
    revision = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff:, expected_digest: nil,
      idempotency_key: SecureRandom.uuid)
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: revision.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: revision.digest)
    revision
  end

  def ach_recipient(routing = "021000021")
    { "id" => recipient_id, "name" => "Synthetic Consultant", "status" => "active", "emails" => [],
      "electronicRoutingInfo" => { "accountNumber" => "1234567890", "routingNumber" => routing,
                                   "electronicAccountType" => "personalChecking" } }
  end

  def stub_ach_recipient(routing = "021000021")
    stub_request(:get, "#{mercury_base}/recipient/#{recipient_id}").to_return(mercury_json(ach_recipient(routing)))
  end

  it "queues an ACH approval without a wire purpose or fee, then settles when the transaction is sent" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_mercury_write(mercury_json(request))

    service.submit!(actor: owner, payout_id: payout.id)
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").with { |posted|
      body = JSON.parse(posted.body)
      body["paymentMethod"] == "ach" && body["amount"] == 5_000 && !body.key?("chargeType") && !body.key?("purpose") &&
        body["idempotencyKey"] == payout.idempotency_key
    }).to have_been_made.once
    expect(payout.reload.payout_status).to eq("pending_approval")

    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -5_000)] }))
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "sent", request_status: "approved", transaction_status: "sent")
    expect(payout.settled_at).to be_present
  end

  it "refuses a Mercury recipient whose routing number does not match the profile" do
    approve_usd_revision
    stub_ach_recipient("011000015")
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["recipient_mismatch"]) }
  end
end
