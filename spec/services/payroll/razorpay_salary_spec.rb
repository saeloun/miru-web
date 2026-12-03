# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::RazorpaySalary do
  include_context "approved mercury consultant payroll"

  let(:service) { described_class.new(run) }
  let(:client) { instance_double(PaymentProviders::RazorpayClient) }

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India terms")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_salary", key_secret: "secret", payout_account_number: "2323230003049615" })
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
  end

  def validation(name)
    { "id" => "fav_synthetic", "status" => "completed",
      "results" => { "account_status" => "active", "registered_name" => name } }
  end

  it "pays the approved INR net by NEFT only after the registered name matches" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Different Person"))

    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)

    expect(payout.name_match).to eq("review")
    expect(payout.validation_status).to eq("active")
    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_name_needs_review") }

    service.confirm_name!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_return({ "id" => "pout_synthetic", "status" => "processing" })
    paid = service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(paid.payout_status).to eq("processing")
    expect(paid.razorpay_payout_id).to eq("pout_synthetic")
    expect(client).to have_received(:create_bank_payout).with(
      hash_including(account_number: "2323230003049615", amount: 6_250_000, currency: "INR", mode: "NEFT", purpose: "salary"),
      idempotency_key: payout.idempotency_key
    )
    expect(client).to have_received(:validate_bank_account).with(
      hash_including(fund_account: hash_including(account_type: "bank_account", bank_account: hash_including(ifsc: "SYNT0000001")))
    )
  end

  it "does not call Razorpay when salary writes are off" do
    revision = approve_revision
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return(nil)
    expect(client).not_to receive(:validate_bank_account)

    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_writes_disabled") }
  end

  it "replaces a failed payout with a new idempotency key and blocks a second India handoff" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    payout.update!(payout_status: "processing", razorpay_payout_id: "pout_failed")
    payout.update!(payout_status: "failed", failure_code: "rejected")

    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)

    expect(payout.reload.released_at).to be_present
    expect(replacement.id).not_to eq(payout.id)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    allow(client).to receive(:create_bank_payout).and_return({ "id" => "pout_retry", "status" => "processing" })
    paid = service.submit!(actor: owner, payout_id: replacement.id, expected_digest: revision.digest)
    expect(paid.payout_status).to eq("processing")
    expect do
      Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
        accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_salary_activity") }
  end

  it "releases an unsent account check for the India handoff and then refuses another RazorpayX payout" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    expect(payout.payout_status).to eq("unsent")

    handoff = Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
      accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)

    expect(handoff).to be_persisted
    expect(payout.reload.released_at).to be_present
    expect(service.review[:lines].first["blockers"]).to include("india_handoff_open")
    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("india_handoff_open") }
    expect(client).to have_received(:validate_bank_account).once
  end
end
