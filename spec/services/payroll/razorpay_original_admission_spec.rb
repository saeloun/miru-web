# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Razorpay original payout admission" do
  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :deletion, { except: %w[ar_internal_metadata schema_migrations] }
    expect(ActiveRecord::Base.connection.open_transactions).to eq(0)
  end

  include_context "approved mercury consultant payroll"

  let(:client) { instance_double(PaymentProviders::RazorpayClient) }
  let(:service) { Payroll::RazorpaySalary.new(run) }

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India terms")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_salary", key_secret: "synthetic-secret", payout_account_number: "2323230003049615" })
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("MIRU_PAYROLL_RAZORPAY_ORIGINAL_ADMISSION_ENVIRONMENT", nil).and_return("test")
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
    allow(client).to receive(:validate_bank_account).and_return({
      "id" => "fav_synthetic", "entity" => "fund_account.validation", "status" => "completed",
      "validation_results" => { "account_status" => "active", "registered_name" => "Synthetic Consultant" },
      "fund_account" => { "id" => "fa_synthetic" }
    })
  end

  it "resumes the same original payout after stopping between the committed claim and network admission" do
    revision = approve_revision
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
    allow(service).to receive(:dispatch_with_current_provider).and_raise(Errno::EINTR)
    allow(client).to receive(:create_bank_payout) do
      phase = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { PayrollRazorpayPayout.find(payout.id).original_dispatch_phase }
      end.value
      expect(phase).to eq("network_possible_v1")
      {
        "id" => "pout_resumed", "status" => "processing", "amount" => payout.amount_minor, "currency" => "INR",
        "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic"
      }
    end

    expect { service.submit!(**arguments) }.to raise_error(Errno::EINTR)
    expect(client).not_to have_received(:create_bank_payout)
    committed = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { PayrollRazorpayPayout.find(payout.id).attributes }
    end.value
    expect(committed).to include("submitted_at" => be_present, "razorpay_payout_id" => nil,
      "payout_status" => "unsent", "idempotency_key" => payout.idempotency_key, "original_dispatch_phase" => "pre_network_v1")
    expect(service.review(actor: owner)[:lines].first.dig("payout", "original_submission_resumable")).to be(true)
    expect(service.review(actor: accounts)[:lines].first.dig("payout", "original_submission_resumable")).to be(false)

    resumed = Payroll::RazorpaySalary.new(run).submit!(**arguments)

    expect(resumed).to have_attributes(id: payout.id, payout_status: "processing", razorpay_payout_id: "pout_resumed")
    expect(client).to have_received(:create_bank_payout).with(
      hash_including(reference_id: payout.idempotency_key, amount: payout.amount_minor),
      idempotency_key: payout.idempotency_key
    ).once
  end

  it "blocks the provider call when the pilot is disabled after network admission commits" do
    revision = approve_revision
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
    switch = "MIRU_PAYROLL_RAZORPAY_ORIGINAL_ADMISSION_ENVIRONMENT"
    allow(service).to receive(:admit_original_wire!).and_wrap_original do |admit, *values, **options|
      admit.call(*values, **options).tap do
        allow(ENV).to receive(:fetch).with(switch, nil).and_return(nil)
      end
    end
    allow(client).to receive(:create_bank_payout).and_raise("provider POST reached after pilot disable")

    expect { service.submit!(**arguments) }.to raise_error(Payroll::MercuryPayment::Blocked, /submission_outcome_unknown/)
    expect(payout.reload).to have_attributes(original_dispatch_phase: "network_possible_v1", razorpay_payout_id: nil)

    allow(ENV).to receive(:fetch).with(switch, nil).and_return("test")
    expect(service.review(actor: owner)[:lines].first.dig("payout", "original_submission_resumable")).to be(false)
    expect { Payroll::RazorpaySalary.new(run).submit!(**arguments) }
      .to raise_error(Payroll::MercuryPayment::Blocked, /submission_outcome_unknown/)
    expect(client).not_to have_received(:create_bank_payout)
  end

  it "consumes proof that a Test Mode payout was not sent before retrying the original reference" do
    revision = approve_revision
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
    allow(client).to receive(:create_bank_payout).and_raise(PaymentProviders::RazorpayClient::NotSent)

    expect(service.submit!(**arguments)).to have_attributes(original_dispatch_phase: "network_possible_v1",
      failure_code: "razorpay_payout_not_sent", submitted_at: be_present)
    expect(service.review(actor: owner)[:lines].first.dig("payout", "original_submission_resumable")).to be(true)
    expect(service.review(actor: accounts)[:lines].first.dig("payout", "original_submission_resumable")).to be(false)

    allow(client).to receive(:create_bank_payout) do
      committed = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { PayrollRazorpayPayout.find(payout.id).failure_code }
      end.value
      expect(committed).to eq("submission_outcome_unknown")
      raise PaymentProviders::RazorpayClient::Error, "Synthetic response lost after sending"
    end
    expect(service.submit!(**arguments)).to be_submission_unknown
    expect(service.review(actor: owner)[:lines].first.dig("payout", "original_submission_resumable")).to be(false)
    expect { service.submit!(**arguments) }.to raise_error(Payroll::MercuryPayment::Blocked, /submission_outcome_unknown/)
    expect(client).to have_received(:create_bank_payout).with(hash_including(reference_id: payout.idempotency_key),
      idempotency_key: payout.idempotency_key).twice
  end

  it "locks the beneficiary until the ordinary payout reservation commits" do
    allow(ENV).to receive(:fetch).with("MIRU_PAYROLL_RAZORPAY_ORIGINAL_ADMISSION_ENVIRONMENT", nil).and_return(nil)
    revision = approve_revision
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    beneficiary_id = employment.id
    beneficiary_available = lambda do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Employment.find(beneficiary_id).with_lock("FOR UPDATE NOWAIT") { true }
        end
      rescue ActiveRecord::LockWaitTimeout
        false
      end.value
    end
    allow(service).to receive(:verified_dispatch_payload!).and_wrap_original do |build, *arguments|
      build.call(*arguments).tap { expect(beneficiary_available.call).to be(false) }
    end
    allow(client).to receive(:create_bank_payout) do
      expect(beneficiary_available.call).to be(true)
      { "id" => "pout_reserved", "status" => "processing", "amount" => payout.amount_minor, "currency" => "INR",
        "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic" }
    end

    service.submit!(actor: owner, payout_id: payout.id, expected_digest: revision.digest)

    expect(payout.reload).to have_attributes(razorpay_payout_id: "pout_reserved", original_dispatch_phase: nil)
    expect(client).to have_received(:create_bank_payout).once
  end

  it "permits exactly one provider call when two requests resume the same committed claim" do
    revision = approve_revision
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: revision.digest)
    arguments = { actor: owner, payout_id: payout.id, expected_digest: revision.digest }
    allow(service).to receive(:dispatch_with_current_provider).and_raise(Errno::EINTR)
    expect { service.submit!(**arguments) }.to raise_error(Errno::EINTR)

    run_id = run.id
    owner_id = owner.id
    entrants = Queue.new
    release = Queue.new
    requests = Queue.new
    allow_any_instance_of(Payroll::RazorpaySalary).to receive(:dispatch_with_current_provider).and_wrap_original do |dispatch, *values, **options|
      entrants << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      Timeout.timeout(60) { release.pop }
      dispatch.call(*values, **options)
    end
    allow(client).to receive(:create_bank_payout) do |payload, idempotency_key:|
      requests << [payload.fetch(:reference_id), idempotency_key]
      { "id" => "pout_competing", "status" => "processing", "amount" => payout.amount_minor, "currency" => "INR",
        "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic" }
    end

    callers = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          caller = Payroll::RazorpaySalary.new(PayrollRun.find(run_id))
          caller.submit!(**arguments.merge(actor: User.find(owner_id)))
          "sent"
        end
      rescue Payroll::MercuryPayment::Blocked => error
        error.codes.join(",")
      end
    end
    backend_pids = Timeout.timeout(60) { [entrants.pop, entrants.pop] }
    expect(backend_pids.uniq.length).to eq(2)
    2.times { release << true }
    expect(callers.map(&:value)).to contain_exactly("sent", "submission_outcome_unknown")
    expect(requests.size).to eq(1)
    expect(requests.pop).to eq([payout.idempotency_key, payout.idempotency_key])
    expect(payout.reload).to have_attributes(original_dispatch_phase: "network_possible_v1", razorpay_payout_id: "pout_competing")
  ensure
    Array(callers).each do |caller|
      release << true
      caller.kill unless caller.join(2)
      caller.join
    end
  end
end
