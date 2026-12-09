# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::RazorpaySalary do
  include_context "approved mercury consultant payroll"

  let(:service) { described_class.new(run) }
  let(:client) { instance_double(PaymentProviders::RazorpayClient) }
  let(:provider) do
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_salary", key_secret: "secret", payout_account_number: "2323230003049615" })
  end

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India terms")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
    provider
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
  end

  def validation(name, id: "fav_synthetic", status: "completed", fund_account_id: "fa_synthetic")
    { "id" => id, "entity" => "fund_account.validation", "status" => status,
      "validation_results" => { "account_status" => ("active" if status == "completed"), "registered_name" => name },
      "fund_account" => { "id" => fund_account_id } }
  end

  def payout_response(payout, id: "pout_synthetic", status: "processing", amount: payout.amount_minor)
    { "id" => id, "status" => status, "amount" => amount, "currency" => "INR", "reference_id" => payout.idempotency_key,
      "fund_account_id" => payout.validated_fund_account_id, "mode" => "NEFT", "purpose" => "salary" }
  end

  it "pays the approved INR net by NEFT only after the registered name matches" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Different Person"))

    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)

    expect(payout.name_match).to eq("review")
    expect(payout.validation_status).to eq("active")
    expect(payout.validated_fund_account_id).to eq("fa_synthetic")
    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_name_needs_review") }

    service.confirm_name!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout, status: "initiated"))
    paid = service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(paid.payout_status).to eq("processing")
    expect(paid.razorpay_payout_id).to eq("pout_synthetic")
    expect(client).to have_received(:create_bank_payout).with(
      hash_including(account_number: "2323230003049615", fund_account_id: "fa_synthetic", amount: 6_250_000,
        currency: "INR", mode: "NEFT", purpose: "salary", reference_id: payout.idempotency_key),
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

  it "clears a proven unsent original claim and reuses the same payout reference" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
    allow(client).to receive(:create_bank_payout).and_raise(PaymentProviders::RazorpayClient::NotSent)

    expect(service.submit!(**arguments)).to have_attributes(submitted_at: nil, razorpay_payout_id: nil, failure_code: "razorpay_payout_not_sent")

    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout))
    expect(service.submit!(**arguments)).to have_attributes(razorpay_payout_id: "pout_synthetic", payout_status: "processing")
    expect(client).to have_received(:create_bank_payout).with(hash_including(reference_id: payout.idempotency_key),
      idempotency_key: payout.idempotency_key).twice
  end

  it "leaves a bank validation pending when refresh returns a different validation ID" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation(nil, status: "created"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(client).to receive(:fetch_bank_validation).with("fav_synthetic")
      .and_return(validation("Synthetic Consultant", id: "fav_other"))

    expect do
      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_validation_response_invalid") }
    expect(payout.reload.validation_status).to eq("pending")
    expect(payout.validation_id).to eq("fav_synthetic")
  end

  it "does not match a pending validation against an edited bank profile" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation(nil, status: "created"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    employment.employee_record.update!(private_details: bank_details.merge("bank_account_name" => "Changed Consultant"))
    allow(client).to receive(:fetch_bank_validation).with("fav_synthetic").and_return(validation("Changed Consultant"))

    expect do
      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_details_changed") }
    expect(payout.reload).to have_attributes(validation_status: "pending", name_match: "pending")
  end

  it "cannot confirm an active validation without a registered name" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation(nil))

    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_validation_response_invalid") }
    expect(service.review[:lines].first["payout"]).to be_nil
  end

  it "cannot activate a validation without a provider fund account ID" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant", fund_account_id: nil))

    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("bank_validation_response_invalid") }
    expect(service.review[:lines].first["payout"]).to be_nil
  end

  it "rejects cross-mode reuse and validates the unsent line again under the new source" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Different Person"), validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    provider.update!(settings: provider.settings.merge("key_id" => "rzp_live_synthetic"))
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
    expect(client).not_to receive(:create_bank_payout)

    expect do
      service.confirm_name!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }
    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }

    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    expect(payout.reload.released_at).to be_present
    expect(replacement.source_context_digest).not_to eq(payout.source_context_digest)
    expect(replacement.source_matches?(provider)).to be(true)
  end

  it "allows same-source credential rotation and read-only refresh after disablement" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    provider.update!(settings: provider.settings.merge("key_id" => "rzp_test_rotated", "key_secret" => "rotated-synthetic"))
    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout))
    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    provider.update!(enabled: false)
    allow(client).to receive(:fetch_bank_payout).with("pout_synthetic").and_return(payout_response(payout, status: "processed"))
    expect(service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest).payout_status).to eq("processed")
  end

  describe "refresh after the configured funding account changes" do
    let(:revision) { approve_revision }
    let(:payout) do
      allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
      validated = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
      validated.update!(payout_status: "processed", razorpay_payout_id: "pout_synthetic", settled_at: Time.current)
      validated
    end
    let(:reversal) do
      payout_response(payout, status: "reversed").merge("entity" => "payout", "debit_account_number" => "2323230003049615")
    end

    before do
      payout
      provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049620"))
    end

    it "records a matched reversal from the original account by reading the original provider ID" do
      allow(PaymentProviders::RazorpayClient).to receive(:new).and_call_original
      readback = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_synthetic").to_return(
        status: 200, body: reversal.to_json, headers: { "Content-Type" => "application/json" }
      )

      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

      expect(readback).to have_been_requested.once
      expect(payout.reload).to have_attributes(razorpay_payout_id: "pout_synthetic", payout_status: "reversed",
        bank_credit_status: "reversed_review", settled_at: Time.current, released_at: nil)
      expect(payout).not_to be_retryable
    end

    it "keeps the original payout held when the account, reversal or payout identity cannot be verified" do
      [
        { "debit_account_number" => nil }, { "debit_account_number" => "2323230003049620" },
        { "status" => "rejected" }, { "reference_id" => SecureRandom.uuid }, { "id" => "pout_other" },
        { "mode" => nil }, { "purpose" => nil }, { "fund_account_id" => nil }
      ].each do |changes|
        allow(client).to receive(:fetch_bank_payout).with("pout_synthetic").and_return(reversal.merge(changes))

        expect do
          service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
        end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["razorpay_payout_source_changed"]) }
        expect(payout.reload.payout_status).to eq("processed")
      end
    end

    it "does not accept a different provider environment even when the original account number is returned" do
      provider.update!(settings: provider.settings.merge("key_id" => "rzp_live_synthetic"))
      allow(client).to receive(:fetch_bank_payout).with("pout_synthetic").and_return(reversal)

      expect do
        service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
      end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["razorpay_payout_source_changed"]) }
      expect(payout.reload.payout_status).to eq("processed")
    end
  end

  it "releases only a confirmed authentication rejection and retries the same approved payout explicitly" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_call_original
    endpoint = "https://api.razorpay.com/v1/payouts"
    payloads = []
    headers = { "X-Payout-Idempotency" => payout.idempotency_key }
    rejected = stub_request(:post, endpoint).with(basic_auth: ["rzp_test_salary", "secret"], headers:).to_return do |request|
      payloads << request.body
      { status: 401, body: { error: { code: "BAD_REQUEST_ERROR", description: "The api key provided is invalid" } }.to_json,
        headers: { "Content-Type" => "application/json", "WWW-Authenticate" => 'Basic realm="Razorpay"' } }
    end

    expect { service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["razorpay_payout_authentication_declined"]) }
    expect(payout.reload).to have_attributes(submitted_at: nil, submitted_by_id: nil, payout_status: "unsent",
      razorpay_payout_id: nil, dispatch_payload_digest: be_present, failure_code: "razorpay_payout_authentication_declined")
    frozen_payload = payout.dispatch_payload_digest
    expect(rejected).to have_been_requested.once

    provider.update!(settings: provider.settings.merge("key_id" => "rzp_test_rotated", "key_secret" => "rotated-synthetic"))
    accepted = stub_request(:post, endpoint).with(basic_auth: ["rzp_test_rotated", "rotated-synthetic"], headers:).to_return do |request|
      payloads << request.body
      { status: 201, body: payout_response(payout).to_json, headers: { "Content-Type" => "application/json" } }
    end
    expect(accepted).not_to have_been_requested

    retried = service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    expect(retried).to have_attributes(id: payout.id, razorpay_payout_id: "pout_synthetic",
      dispatch_payload_digest: frozen_payload, payout_status: "processing")
    expect(accepted).to have_been_requested.once
    expect(payloads.size).to eq(2)
    expect(payloads.first).to eq(payloads.last)
  end

  it "holds legacy and changed-source unresolved submissions" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    expect(client).to receive(:create_bank_payout).once.and_raise(PaymentProviders::RazorpayClient::Error)
    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049620"))

    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }
    PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: nil)
    expect do
      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }
    expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    expect(payout.reload.released_at).to be_nil
  end

  it "preserves provider evidence that arrives before the rejected claim can be cleared" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_raise(PaymentProviders::RazorpayClient::BankPayoutAuthenticationDeclined)
    allow(service).to receive(:clear_unapplied_claim!).and_wrap_original do |clear, claimed, **options|
      claimed.payroll_run.with_lock do
        PayrollRazorpayPayout.lock.find(claimed.id).observe_provider_status!(
          external_id: "pout_observed", status: "processing", failure_code: nil
        )
      end
      clear.call(claimed, **options)
    end

    result = service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    expect(result).to have_attributes(razorpay_payout_id: "pout_observed", payout_status: "processing", submitted_at: be_present)
    expect(client).to have_received(:create_bank_payout).once
  end

  it "requires revalidation after a new approval even when the payout amount is unchanged" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    current = approve_revision(parent: revision.digest)
    expect(client).not_to receive(:create_bank_payout)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: current.digest)
    end.to raise_error(Payroll::Workflow::Conflict, /prepared on an earlier revision/)

    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: current.digest)
    expect(replacement).to have_attributes(payroll_revision_id: current.id, amount_minor: payout.amount_minor)
    expect(payout.reload).to have_attributes(released_at: be_present, submitted_at: nil)
  end

  it "resumes the same salary payout after an interruption before dispatch is claimed" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(service).to receive(:dispatch_payout!).and_raise(Errno::EINTR)
    expect(client).not_to receive(:find_bank_payouts)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Errno::EINTR)

    expect(payout.reload.submitted_at).to be_nil
    expect(payout.dispatch_payload_digest).to match(/\A[0-9a-f]{64}\z/)
    expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    expect(client).to receive(:create_bank_payout).with(
      hash_including(reference_id: payout.idempotency_key, amount: payout.amount_minor),
      idempotency_key: payout.idempotency_key
    ).once do
      expect do
        described_class.new(run).submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
      end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("submission_outcome_unknown") }
      payout_response(payout)
    end

    resumed = described_class.new(run).submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(resumed).to have_attributes(id: payout.id, payout_status: "processing", razorpay_payout_id: "pout_synthetic")
    expect(resumed.submitted_at).to be_present
  end

  it "requires a fresh payout when the funding source changes before dispatch is claimed" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(service).to receive(:dispatch_payout!).and_raise(Errno::EINTR)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Errno::EINTR)

    provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049620"))
    expect(client).not_to receive(:create_bank_payout)
    expect do
      described_class.new(run).submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }

    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    expect(payout.reload).to have_attributes(released_at: be_present, submitted_at: nil)
  end

  it "does not send and clears only the unsent claim when the provider is disabled after claiming dispatch" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(service).to receive(:claim_dispatch!).and_wrap_original do |claim, *args, **kwargs|
      claim.call(*args, **kwargs).tap { provider.update!(enabled: false) }
    end
    expect(client).not_to receive(:create_bank_payout)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpayx_not_configured") }
    expect(payout.reload).to have_attributes(submitted_at: nil, submitted_by_id: nil, razorpay_payout_id: nil,
      released_at: nil, payout_status: "unsent", dispatch_payload_digest: be_present)
  end

  it "does not send with outdated credentials when the same test key ID is rotated after claiming dispatch" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(service).to receive(:claim_dispatch!).and_wrap_original do |claim, *args, **kwargs|
      claim.call(*args, **kwargs).tap { provider.update!(key_secret: "rotated-synthetic-secret") }
    end
    expect(client).not_to receive(:create_bank_payout)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_payout_source_changed") }
    expect(payout.reload).to have_attributes(submitted_at: nil, submitted_by_id: nil, razorpay_payout_id: nil,
      released_at: nil, dispatch_payload_digest: be_present)
  end

  it "keeps a timed-out salary submission reserved across retries, revisions and manual handoffs" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    expect(client).to receive(:create_bank_payout).once.and_raise(PaymentProviders::RazorpayClient::Error, "timed out")

    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).to be_submission_unknown
    expect(service.review[:lines].first.dig("payout", "payout_status")).to eq("submission_unknown")
    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("submission_outcome_unknown") }
    expect do
      Payroll::MercuryRevisionGuard.new(run).check!("lines" => [])
    end.to raise_error(Payroll::Workflow::Conflict, /RazorpayX salary payout exists/)
    expect do
      Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
        accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_salary_activity") }
  end

  it "keeps the reservation when a terminal response omits the payout ID" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout, id: nil, status: "failed"))

    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).to be_submission_unknown
    expect(payout).not_to be_retryable
    expect(service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)).to eq(payout)
  end

  describe "refreshing an unconfirmed submission" do
    let(:revision) { approve_revision }
    let(:payout) { service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest) }
    let(:lookup_params) { { reference_id: payout.provider_reference, fund_account_id: payout.validated_fund_account_id } }
    let(:listed_payout) { payout_response(payout).merge("entity" => "payout") }

    before do
      allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
      expect(client).to receive(:create_bank_payout).once.and_raise(PaymentProviders::RazorpayClient::Error, "timed out")
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end

    it "recovers the exact payout and uses its ID on later refreshes" do
      expect(client).to receive(:find_bank_payouts).with(**lookup_params).once
        .and_return("entity" => "collection", "count" => 1, "items" => [listed_payout])
      expect(client).to receive(:fetch_bank_payout).with("pout_synthetic").once
        .and_return(payout_response(payout, status: "processed"))

      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
      expect(payout.reload).to have_attributes(razorpay_payout_id: "pout_synthetic", payout_status: "processing")
      service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
      expect(payout.reload.payout_status).to eq("processed")
    end

    it "keeps the hold when the lookup has no single exact, valid payout" do
      collection = { "entity" => "collection", "count" => 1 }
      results = [
        collection.merge("count" => 0, "items" => []),
        collection.merge("count" => 2, "items" => [listed_payout, listed_payout.merge("id" => "pout_other")]),
        collection.merge("items" => [nil, listed_payout]),
        collection.merge("items" => [listed_payout.merge("reference_id" => "different")]),
        collection.merge("items" => [listed_payout.except("mode")]),
        collection.merge("items" => [listed_payout.merge("status" => "unrecognized")])
      ]

      results.each do |result|
        allow(client).to receive(:find_bank_payouts).with(**lookup_params).and_return(result)
        expect do
          service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
        end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("submission_outcome_unknown") }
      end
      expect(payout.reload).to be_submission_unknown
      expect(payout).to have_attributes(razorpay_payout_id: nil, released_at: nil)
    end
  end

  describe "matching a known provider payout to a claimed submission" do
    let(:revision) { approve_revision }
    let(:payout) { service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest) }
    let(:known_id) { "pout_known" }
    let(:debit_account) { provider.payout_account_number }
    let(:readback) do
      payout_response(payout, id: known_id).merge("entity" => "payout", "debit_account_number" => debit_account,
        "status_details" => { "description" => "Synthetic private provider detail" })
    end

    before do
      allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
      payout.update!(submitted_at: 1.minute.ago, submitted_by: owner, dispatch_payload_digest: "d" * 64)
    end

    def match_known(actor: owner, id: known_id, digest: revision.digest)
      service.match_payout!(actor:, payout_id: payout.id, provider_payout_id: id, expected_digest: digest)
    end

    it "binds an exact known payout by GET after the configured debit account changes and replays without another GET" do
      original = payout.attributes
      debit_account
      provider.update!(settings: provider.settings.merge("payout_account_number" => "00000009876"), enabled: false)
      allow(PaymentProviders::RazorpayClient).to receive(:new).and_call_original
      request = stub_request(:get, "https://api.razorpay.com/v1/payouts/#{known_id}").to_return(
        status: 200, body: readback.merge("status" => "failed").to_json, headers: { "Content-Type" => "application/json" }
      )

      expect(match_known).to eq(payout)
      expect(payout.reload).to have_attributes(razorpay_payout_id: known_id, payout_status: "failed", failure_code: nil)
      expect(payout.attributes.except("razorpay_payout_id", "payout_status", "updated_at")).to eq(original.except("razorpay_payout_id", "payout_status", "updated_at"))
      expect(described_class.new(run).match_payout!(actor: owner, payout_id: payout.id, provider_payout_id: known_id,
        expected_digest: revision.digest)).to eq(payout)
      expect(request).to have_been_requested.once
      expect(a_request(:post, "https://api.razorpay.com/v1/payouts")).not_to have_been_made
      expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    end

    it "keeps the claim held for an incompatible response or a terminal no-transfer observation" do
      original = payout.attributes
      mismatches = [{ "id" => "pout_other" }, { "reference_id" => "different" }, { "amount" => payout.amount_minor + 1 },
        { "currency" => "USD" }, { "entity" => nil }, { "mode" => nil }, { "purpose" => nil }, { "fund_account_id" => nil },
        { "debit_account_number" => "00000009876" }, { "status" => "rejected" }, { "status" => "cancelled" }, { "status" => "unknown" }]
      mismatches.each do |changes|
        allow(client).to receive(:fetch_bank_payout).with(known_id).and_return(readback.merge(changes))
        expect { match_known }.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_readback_unverified"]) }
      end

      expect(payout.reload.attributes).to eq(original)
      expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    end

    it "rejects an unclaimed payout, invalid ID, stale revision or unauthorized actor before any lookup" do
      expect(client).not_to receive(:fetch_bank_payout)
      expect { match_known(id: "pout_known/other") }.to raise_error(Payroll::MercuryPayment::Blocked)
      expect { match_known(digest: "f" * 64) }.to raise_error(Payroll::Workflow::Conflict, /Revision changed/)
      expect { match_known(actor: accounts) }.to raise_error(Payroll::Workflow::NotAuthorized)

      payout.update!(submitted_at: nil, submitted_by: nil)
      expect { match_known }.to raise_error(Payroll::MercuryPayment::Blocked)
      expect(payout.reload).to have_attributes(payout_status: "unsent", razorpay_payout_id: nil, submitted_at: nil)
    end
  end

  it "does not trust a terminal response for a different amount" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout, status: "failed", amount: payout.amount_minor + 1))

    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).to be_submission_unknown
    expect(payout).not_to be_retryable
  end

  it "does not trust a payout response for a different fund account" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    allow(client).to receive(:create_bank_payout).and_return(payout_response(payout, status: "processed").merge("fund_account_id" => "fa_other"))

    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).to be_submission_unknown
    expect(payout.razorpay_payout_id).to be_nil
  end

  it "does not create a payout after the same entitlement enters the manual handoff" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
      accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    expect(client).not_to receive(:create_bank_payout)

    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("india_handoff_activity") }
  end

  it "does not use a disabled provider for salary writes" do
    revision = approve_revision
    company.payments_providers.find_by!(name: PaymentsProvider::RAZORPAY_PROVIDER).update!(enabled: false)
    expect(client).not_to receive(:validate_bank_account)

    expect do
      service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpayx_not_configured") }
  end

  it "keeps a failed payout protected even if a reversal arrives before a processed observation" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    payout.update!(payout_status: "processing", razorpay_payout_id: "pout_failed")
    payout.update!(payout_status: "failed", failure_code: "rejected")
    expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    expect(service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)).to eq(payout)
    allow(client).to receive(:fetch_bank_payout).with("pout_failed")
      .and_return(payout_response(payout, id: "pout_failed", status: "reversed"))
    service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).not_to be_retryable
    expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    expect(service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)).to eq(payout)
  end

  it "replaces a definitively rejected pending approval with a fresh idempotency key" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    payout.update!(payout_status: "pending", razorpay_payout_id: "pout_rejected")
    allow(client).to receive(:fetch_bank_payout).with("pout_rejected")
      .and_return(payout_response(payout, id: "pout_rejected", status: "rejected"))
    service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload.payout_status).to eq("rejected")
    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)

    expect(payout.reload.released_at).to be_present
    expect(replacement.id).not_to eq(payout.id)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    allow(client).to receive(:create_bank_payout).and_return(payout_response(replacement, id: "pout_retry"))
    paid = service.submit!(actor: owner, payout_id: replacement.id, expected_digest: revision.digest)
    expect(paid.payout_status).to eq("processing")
    expect do
      Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
        accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("razorpay_salary_activity") }
  end

  it "validates a replacement under a new funding account after definitive rejection" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    payout.update!(payout_status: "pending", razorpay_payout_id: "pout_rejected")
    allow(client).to receive(:fetch_bank_payout).with("pout_rejected")
      .and_return(payout_response(payout, id: "pout_rejected", status: "rejected"))
    expect(service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest).payout_status).to eq("rejected")

    account_number = "2323230003049620"
    provider.update!(settings: provider.settings.merge("payout_account_number" => account_number))
    replacement = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)

    expect(payout.reload).to have_attributes(payout_status: "rejected", released_at: be_present)
    expect(replacement.id).not_to eq(payout.id)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    expect(replacement).to be_source_matches(provider)
    expect(client).to have_received(:validate_bank_account).with(hash_including(account_number:))
  end

  it "keeps a payout reserved after a stale response or a reversal after processing completed" do
    revision = approve_revision
    allow(client).to receive(:validate_bank_account).and_return(validation("Synthetic Consultant"))
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    payout.update!(payout_status: "processed", razorpay_payout_id: "pout_synthetic", settled_at: Time.current)
    allow(client).to receive(:fetch_bank_payout).with("pout_synthetic")
      .and_return(payout_response(payout, status: "queued"), payout_response(payout, status: "reversed"))

    expect(service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest).payout_status).to eq("processed")
    expect(service.refresh!(actor: owner, payout_id: payout.id, expected_digest: revision.digest).payout_status).to eq("reversed")
    expect(payout.reload).not_to be_retryable
    expect(PayrollRazorpayPayout.bank_activity).to exist(id: payout.id)
    expect(service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)).to eq(payout)
  end
end
