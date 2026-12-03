# frozen_string_literal: true

require "rails_helper"

RSpec.describe "USD consultant revision" do
  include_context "approved mercury consultant payroll"

  let(:run) do
    PayrollRun.create!(company:, period: Date.new(2026, 11, 1), currency: "USD",
      accounts_reviewer: accounts, final_reviewer: owner)
  end
  let(:cutoff) { Date.current.iso8601 }

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    employment.update!(joined_at: Date.new(2020, 1, 1))
    ConsultantCompensation.where(employment:).delete_all
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 5_000,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "us_mercury", legal_entity_name: legal_name,
      change_reason: "USD ACH terms")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment
  end

  it "pays the monthly USD fee and keeps that consultant off the INR run" do
    revision = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff:, expected_digest: nil,
      idempotency_key: SecureRandom.uuid)
    line = revision.payroll_payload["lines"].sole
    expect(revision.approval_issues).to eq([])
    expect(line["currency"]).to eq("USD")
    expect(line.dig("amounts", "net_minor")).to eq(500_000)

    inr_run = PayrollRun.create!(company:, period: Date.new(2026, 11, 1), currency: "INR",
      accounts_reviewer: accounts, final_reviewer: owner)
    listed = Payroll::ConsultantRevision.new(inr_run, actor: accounts).preparation(cutoff:)
    expect(listed.pluck(:employment_id)).not_to include(employment.id)
  end
end
