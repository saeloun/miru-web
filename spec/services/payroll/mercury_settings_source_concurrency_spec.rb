# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury ACH source changes" do
  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  include_context "approved mercury USD consultant payroll"

  let(:setup) { Payroll::MercurySetup.new(company) }
  let(:payment) { Payroll::MercuryUsdPayment.new(run) }
  let(:source) { PayrollMercuryConnection.find_by!(company:) }
  let(:replacement_account_id) { "55555555-5555-4555-8555-555555555555" }
  let(:payout) do
    approve_usd_revision
    stub_ach_recipient
    payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
  end

  def start_on_another_connection(&block)
    backend = Queue.new
    worker = Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        backend << connection.select_value("SELECT pg_backend_pid()")
        block.call
      end
    end
    [worker, Timeout.timeout(5) { backend.pop }]
  end

  def blocked_on_current_connection?(pid, worker)
    Timeout.timeout(5) do
      loop do
        waiting = ApplicationRecord.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{Integer(pid)}))")
        break waiting if waiting || worker.join(0.01)
      end
    end
  end

  it "rechecks the funding source when settings win after the advisory fence is lost" do
    payout_id = payout.id
    old_request = stub_mercury_write(mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000)))
    allow(PayrollMercuryConnection).to receive(:with_settings_lock).and_yield
    submission = nil
    waited_for_settings = nil

    source.with_lock do
      setup.save!(actor: owner, attributes: { source_account_id: replacement_account_id })
      submission, pid = start_on_another_connection do
        payment.submit!(actor: owner, payout_id:)
        :submitted
      rescue Payroll::MercuryPayment::Blocked => error
        error.codes
      end
      waited_for_settings = blocked_on_current_connection?(pid, submission)
    end

    expect(waited_for_settings).to be(true)
    expect(Timeout.timeout(5) { submission.value }).to eq(["connection_missing"])
    expect(payout.reload).to have_attributes(submitted_at: nil, provider_request_id: nil)
    expect(source.reload.source_account_id).to eq(replacement_account_id)
    expect(old_request).not_to have_been_requested
  ensure
    submission&.join(5)
  end

  it "checks the committed payout when the claim wins after the advisory fence is lost" do
    payout_id = payout.id
    old_request = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_timeout
    allow(PayrollMercuryConnection).to receive(:with_settings_lock).and_yield
    claim_ready = Queue.new
    release_claim = Queue.new
    submission = settings = nil
    allow(payment).to receive(:ensure_submittable!).and_wrap_original do |original, *arguments, **keywords|
      original.call(*arguments, **keywords).tap do
        claim_ready << true
        Timeout.timeout(10) { release_claim.pop }
      end
    end

    submission, claim_pid = start_on_another_connection do
      payment.submit!(actor: owner, payout_id:)
    rescue Payroll::Workflow::Conflict => error
      error.message
    end
    Timeout.timeout(5) { claim_ready.pop }
    settings, settings_pid = start_on_another_connection do
      setup.save!(actor: owner, attributes: { source_account_id: replacement_account_id })
    rescue Payroll::Workflow::Conflict => error
      error.message
    end
    waited_for_claim = Timeout.timeout(5) do
      loop do
        waiting = ApplicationRecord.connection.select_value("SELECT #{Integer(claim_pid)} = ANY(pg_blocking_pids(#{Integer(settings_pid)}))")
        break waiting if waiting || settings.join(0.01)
      end
    end
    release_claim << true

    expect(waited_for_claim).to be(true)
    expect(Timeout.timeout(5) { settings.value }).to include("Resolve the ACH payout")
    expect(Timeout.timeout(5) { submission.value }).to include("Confirm the request in Mercury")
    expect(source.reload.source_account_id).to eq(account_id)
    expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: be_present, provider_request_id: nil)
    expect(old_request).to have_been_requested.once
  ensure
    release_claim << true
    submission&.join(5)
    settings&.join(5)
  end

  it "waits for a reversal and keeps the funding source when PTO reconciliation is unresolved" do
    payout.update!(submitted_by: owner, submitted_at: Time.current, provider_request_id: request_id, request_status: "approved",
      payout_status: "sent", transaction_status: "sent", provider_transaction_id: mercury_transaction.fetch("id"), settled_at: Time.current)
    source_id = source.id
    settings = nil
    waited_for_reversal = nil

    payout.with_lock do
      payout.update!(payout_status: "reversed", transaction_status: "reversed", pto_reconciliation_required: true)
      settings, pid = start_on_another_connection do
        setup.save!(actor: owner, attributes: { source_account_id: replacement_account_id })
        :saved
      rescue Payroll::Workflow::Conflict => error
        error.message
      end
      waited_for_reversal = blocked_on_current_connection?(pid, settings)
    end

    expect(waited_for_reversal).to be(true)
    expect(Timeout.timeout(5) { settings.value }).to include("Resolve the ACH payout")
    expect(PayrollMercuryConnection.find(source_id).source_account_id).to eq(account_id)
    expect(payout.reload).to have_attributes(transaction_status: "reversed", pto_reconciliation_required: true)
  ensure
    settings&.join(5)
  end
end
