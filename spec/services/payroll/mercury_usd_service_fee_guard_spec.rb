# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury ACH service fee protection" do
  include_context "approved mercury USD consultant payroll"

  let(:fees) { Payroll::ServiceFeeReview.new(employment, actor: owner) }
  let(:period) { run.period.strftime("%Y-%m") }
  let(:service) { Payroll::MercuryUsdPayment.new(run) }
  let(:payout) do
    fees.record!(**fee_command(amount: "4900"))
    record_synthetic_pto_treatment
    approve_usd_revision
    stub_ach_recipient
    service.link!(actor: owner, employment_id: employment.id, recipient_id:)
  end

  def fee_command(amount:)
    summary = fees.summary(period:)
    { period:, amount:, reason: "Agreed synthetic service fee", expected_digest: summary.fetch(:digest),
      expected_review_id: summary.dig(:current_review, :id).to_s, idempotency_key: SecureRandom.uuid }
  end

  it "keeps the fee protected while a linked payout is open and allows a review after release" do
    expect(payout).to have_attributes(amount_minor: 490_000, payout_status: "unsent", submitted_at: nil)

    expect { fees.record!(**fee_command(amount: "4800")) }
      .to raise_error(Payroll::Workflow::Conflict, /Bank activity protects/)

    payout.update!(released_at: Time.current)
    expect(fees.record!(**fee_command(amount: "4800")).fetch(:recorded_review)).to include(amount: "4800.0")
  end

  it "rejects a raw successor insert while a terminal ACH payout remains open" do
    payout.update!(payout_status: "reversed", transaction_status: "reversed", provider_request_id: request_id, settled_at: Time.current)
    original = ConsultantServiceFeeReview.where(employment:).sole
    successor = original.attributes.except("id").merge("previous_review_id" => original.id,
      "idempotency_key" => "synthetic-raw-ach-successor", "amount_minor" => 480_000)

    expect do
      ConsultantServiceFeeReview.transaction(requires_new: true) { ConsultantServiceFeeReview.insert_all!([successor]) }
    end.to raise_error(ActiveRecord::StatementInvalid, /protected bank activity/)
    expect(ConsultantServiceFeeReview.where(employment:).sole).to eq(original)
  end
end
