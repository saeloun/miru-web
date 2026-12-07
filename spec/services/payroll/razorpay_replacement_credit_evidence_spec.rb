# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Razorpay sandbox replacement credit evidence" do
  before(:each, :committed_credit_evidence) do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    expect(ActiveRecord::Base.connection_pool.with_connection(&:transaction_open?)).to be(false)
  end

  include_context "approved mercury consultant payroll"

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  let(:service) { Payroll::RazorpayReplacementCreditEvidence.new(run) }
  let(:provider) do
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
  end
  let(:fixture) { Rails.root.join("spec/support/fixtures/pdf-file.pdf") }
  let(:expense) do
    create(:expense, company:, user: worker, amount: 5_000, currency: "INR", date: Date.new(2026, 11, 2),
      status: :approved, approved_at: 1.minute.ago).tap do |entry|
      File.open(fixture) do |file|
        entry.receipts.attach(io: file, filename: "expense.pdf", content_type: "application/pdf")
      end
    end
  end
  let(:original) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      consultant_compensation: @compensation, prepared_by: owner, submitted_by: owner,
      amount_minor: @revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"),
      bank_details_digest: synthetic_india_bank_digest, account_mask: "9012", idempotency_key: SecureRandom.uuid,
      source_context_digest: PayrollRazorpayPayout.source_digest(provider), validated_fund_account_id: "fa_original",
      razorpay_payout_id: "pout_original", submitted_at: 1.hour.ago, settled_at: 30.minutes.ago,
      payout_status: "reversed", validation_status: "active", name_match: "matched")
  end
  let(:amount) { format("%.2f", original.amount_minor.to_d / 100) }
  let(:receipt) { upload_receipt }

  def upload_receipt
    copy = Tempfile.new(["synthetic-beneficiary-credit", ".pdf"])
    copy.binmode
    copy.write(fixture.binread + "\n% Synthetic recipient credit evidence\n")
    copy.rewind
    ActionDispatch::Http::UploadedFile.new(tempfile: copy, filename: "beneficiary.pdf", type: "application/pdf")
  end

  before do
    @compensation = ConsultantCompensation.create!(employment:, created_by: owner, effective_on: run.period, monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India funding")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours: "1")
    @revision = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, expense_ids: [expense.id], acknowledged: true }], cutoff: Date.current.iso8601,
      expected_digest: nil, idempotency_key: "credit-evidence-original")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: @revision.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: @revision.digest)
    original.create_bank_credit!(**Payroll::IndiaCredit.attributes(run, amount:, credited_on: Date.current.iso8601,
      reference: "Synthetic original credit"), company:, actor: accounts)
    original.update_columns(credit_settled_at: Time.current)
    reservation = PayrollExpenseReservation.find_by!(payroll_run: run, expense:)
    expense.mark_paid!(payroll_reservation: reservation)
    reservation.update!(settled_at: Time.current)
    retain_invoice
    Payroll::PtoRecovery.append(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:), "settled")
    Payroll::PtoRecovery.returned!(run, employment.id, payroll_revision_id: @revision.id)
    prepare_processed_replacement
  end

  after { receipt.tempfile.close! }

  def retain_invoice
    pdf = File.open(fixture) do |file|
      ActiveStorage::Blob.create_and_upload!(io: file, filename: "original.pdf", content_type: "application/pdf")
    end
    preparation = PayrollInvoicePreparation.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      actor: accounts, facts: { "mode" => "existing" }, command_digest: "a" * 64,
      idempotency_key: "retained-original", original_blob: pdf)
    @invoice = PayrollConsultantInvoice.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      preparation:, issuer: worker, payroll_razorpay_payout: original, pdf_blob: pdf, original_blob: pdf,
      snapshot: { "razorpay_credit_id" => original.bank_credit.id }, mode: "existing", number_digest: "b" * 64,
      issued_on: Date.current, financial_year: "2026-2027")
    @delivery = @invoice.payroll_consultant_invoice_deliveries.create!(attempt_number: 1)
  end

  def prepare_processed_replacement
    service = Payroll::RazorpayRecoveryEvidence.new(run)
    upload = Rack::Test::UploadedFile.new(fixture, "application/pdf")
    document = service.record!(actor: accounts, payout_id: original.id, expected_digest: @revision.digest,
      kind: "bank_statement", reference: "Synthetic statement", idempotency_key: "credit-evidence-return",
      file: ActionDispatch::Http::UploadedFile.new(tempfile: upload.tempfile, filename: "return.pdf", type: "application/pdf"))
    service.record_bank_return!(actor: accounts, payout_id: original.id, expected_digest: @revision.digest, document_id: document.id,
      amount:, returned_on: Date.current.iso8601, reference: "Synthetic return")
    service.confirm_full_return!(actor: accounts, payout_id: original.id, expected_digest: @revision.digest, reason: "Synthetic return verified")
    prepared_revision = approve_revision(payload: @revision.payroll_payload, parent: @revision.digest)
    approval = service.bind_replacement_revision!(actor: owner, payout_id: original.id, expected_digest: prepared_revision.digest)
    @preparation = service.prepare_replacement!(actor: owner, payout_id: original.id, approval_id: approval.id,
      expected_digest: prepared_revision.digest)
    @dispatch = PayrollRazorpayReplacementDispatch.create!(preparation: @preparation, claimed_by: owner, amount_minor: original.amount_minor,
      source_context_digest: original.source_context_digest, fund_account_id: original.validated_fund_account_id,
      payload_digest: "a" * 64, wire_admission_enabled: true, claimed_at: Time.current)
    admitted_revision = approve_revision(payload: prepared_revision.payroll_payload, parent: prepared_revision.digest)
    admitted = service.bind_replacement_revision!(actor: owner, payout_id: original.id, expected_digest: admitted_revision.digest)
    @admission = PayrollRazorpayWireAdmission.create!(dispatch: @dispatch, approval: admitted, admitted_at: Time.current)
    @dispatch.observe_provider_status!("pout_replacement", "processed")
    @current = workflow.revise!(actor: accounts, payload: admitted_revision.payroll_payload,
      expected_digest: admitted_revision.digest, idempotency_key: "credit-evidence-current-draft")
  end

  def record(**changes)
    service.record!(**{ actor: accounts, payout_id: original.id, preparation_reference: @preparation.reference,
      expected_digest: @current.digest, amount:, credited_on: Date.current.iso8601, reference: "Synthetic new beneficiary credit",
      file: receipt }.merge(changes))
  end

  def detail(**changes)
    body = { id: "pout_replacement", entity: "payout", status: "processed", mode: "NEFT", purpose: "salary",
             amount: original.amount_minor, currency: "INR", fund_account_id: original.validated_fund_account_id,
             reference_id: "rep-#{@preparation.reference}", debit_account_number: provider.payout_account_number }
    stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_replacement")
      .with(basic_auth: [provider.key_id, provider.key_secret]).to_return do
        yield if block_given?
        { body: body.merge(changes).to_json, headers: { "Content-Type" => "application/json" } }
      end
  end

  it "records one verified receipt on the historical admission without settling payroll or changing the original" do
    readback = detail
    retained = [original, original.bank_credit, @dispatch.reload, @invoice, @delivery, expense.reload]
    before = retained.map(&:attributes)
    pto = PayrollPtoRecovery.where(payroll_run: run).order(:id).map(&:attributes)
    expenses = PayrollExpenseReservation.where(payroll_run: run).order(:id).map(&:attributes)

    evidence = nil
    expect { evidence = record }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(evidence).to have_attributes(dispatch: @dispatch, wire_admission: @admission, original_credit: original.bank_credit,
      capture_revision: @current, actor: accounts, amount_minor: original.amount_minor)
    expect(evidence.receipt_blob.download).to eq(receipt.tempfile.tap(&:rewind).read)
    evidence.receipt_blob.update_column(:created_at, 3.hours.ago)
    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(evidence.receipt_blob.reload.download).to eq(receipt.tempfile.tap(&:rewind).read)
    expect(record(reference: "syntheticnewbeneficiarycredit")).to eq(evidence)
    expect { record(reference: "A conflicting receipt") }.to raise_error(Payroll::Workflow::Conflict)
    expect(readback).to have_been_requested.once
    expect(retained.map { |row| row.reload.attributes }).to eq(before)
    expect(@invoice.pdf_blob.download).to eq(fixture.binread)
    expect(Payroll::ConsultantInvoiceDelivery.credit_review?(@invoice)).to be(true)
    expect(PayrollPtoRecovery.where(payroll_run: run).order(:id).map(&:attributes)).to eq(pto)
    expect(PayrollExpenseReservation.where(payroll_run: run).order(:id).map(&:attributes)).to eq(expenses)
    expect(PayrollIndiaCredit.count).to eq(1)
    expect(a_request(:post, /razorpay\.com/)).not_to have_been_made

    expect do
      PayrollRazorpayReplacementCreditEvidence.transaction(requires_new: true) do
        PayrollRazorpayReplacementCreditEvidence.where(id: evidence.id).delete_all
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /credit evidence is immutable/)

    WebMock.reset_executed_requests!
    reversal = detail(status: "reversed")
    Payroll::RazorpayReplacementDispatch.new(run).readback!(actor: owner, payout_id: original.id, preparation_reference: @preparation.reference)
    expect(evidence.reload).to be_under_review
    expect { record }.to raise_error(Payroll::Workflow::Conflict)
    expect(reversal).to have_been_requested.once
    expect(PayrollRazorpayReplacementCreditEvidence.sole).to eq(evidence)
    expect(@invoice.reload.attributes).to eq(before[3])
  end

  it "rejects an unassigned actor, stale digest and mismatched readback before retaining credit" do
    expect { record(actor: owner) }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect { record(expected_digest: @revision.digest) }.to raise_error(Payroll::Workflow::Conflict)
    expect { record(amount: "1.00") }.to raise_error(Payroll::Workflow::Conflict)
    expect do
      expect { record(reference: original.bank_credit.reference) }
        .to raise_error(Payroll::Workflow::Conflict, "Provide distinct evidence of the beneficiary credit")
    end.not_to change(ActiveStorage::Blob, :count)
    expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
    readback = detail(debit_account_number: "987654321")
    expect { record }.to raise_error(Payroll::Workflow::Conflict)
    expect(readback).to have_been_requested.once
    provider.update!(key_id: "rzp_live_synthetic")
    WebMock.reset_executed_requests!
    expect { record }.to raise_error(Payroll::Workflow::Conflict)
    expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
  end

  it "retains an addressable private receipt when storage deletion fails and retries cleanup" do
    detail(status: "reversed")
    storage = ActiveStorage::Blob.service
    uploaded_key = nil
    allow(storage).to receive(:upload).and_wrap_original do |upload, key, io, **options|
      uploaded_key = key
      upload.call(key, io, **options)
    end
    allow(storage).to receive(:delete).and_wrap_original do |delete, key|
      raise IOError, "Synthetic storage delete failure" if key == uploaded_key

      delete.call(key)
    end

    expect { record }.to raise_error(Payroll::Workflow::Conflict, /could not be verified as processed/)
    expect(uploaded_key).to be_present
    staged = ActiveStorage::Blob.find_by(key: uploaded_key)
    expect(staged).to be_present
    expect(storage.exist?(uploaded_key)).to be(true)
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
    expect(Payroll::RazorpayReplacementReceiptCleanupJob).to have_been_enqueued.with(staged.id)

    allow(storage).to receive(:delete).and_call_original
    Payroll::RazorpayReplacementReceiptCleanupJob.new.perform(staged.id)
    expect(storage.exist?(uploaded_key)).to be(false)
    expect(ActiveStorage::Blob.exists?(staged.id)).to be(false)
  ensure
    if storage && uploaded_key
      allow(storage).to receive(:delete).and_call_original
      storage.delete(uploaded_key)
    end
  end

  it "keeps a retained receipt and an unrelated private blob during cleanup" do
    readback = detail
    evidence = record
    retained = evidence.receipt_blob
    unrelated = @invoice.pdf_blob

    [retained, unrelated].each do |blob|
      Payroll::RazorpayReplacementReceiptCleanupJob.new.perform(blob.id)
      expect(blob.reload.service.exist?(blob.key)).to be(true)
    end
    expect(PayrollRazorpayReplacementCreditEvidence.sole).to eq(evidence)
    expect(readback).to have_been_requested.once
  end

  it "discards the staged private receipt when authenticated provider verification times out" do
    blob_ids = ActiveStorage::Blob.ids
    staged = nil
    read = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_replacement")
      .with(basic_auth: [provider.key_id, provider.key_secret]).to_return do
        staged = ActiveStorage::Blob.where.not(id: blob_ids).sole
        expect(staged.service.exist?(staged.key)).to be(true)
        raise Net::ReadTimeout
      end

    expect do
      expect { record }.to raise_error(Payroll::Workflow::Conflict, "The exact test replacement payout could not be verified as processed")
    end.not_to change(ActiveStorage::Blob, :count)
    expect(read).to have_been_requested.once
    expect(staged.service.exist?(staged.key)).to be(false)
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
    expect(a_request(:post, /razorpay\.com/)).not_to have_been_made
  end

  it "rejects public storage with a specific conflict before uploading or reading the provider" do
    storage = ActiveStorage::Blob.service
    allow(storage).to receive(:public?).and_return(true)
    allow(storage).to receive(:upload).and_call_original

    expect do
      expect { record }.to raise_error(Payroll::Workflow::Conflict, "Private beneficiary receipt storage is required")
    end.not_to change(ActiveStorage::Blob, :count)
    expect(storage).not_to have_received(:upload)
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
    expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
  end

  it "replays the retained receipt after a separate handoff later records the same reference" do
    reference = "Synthetic shared ledger reference"
    readback = detail
    evidence = record(reference:)
    other_run = PayrollRun.create!(company:, period: run.period.next_month, currency: run.currency,
      accounts_reviewer: accounts, final_reviewer: owner)
    create(:timesheet_entry, user: worker, project: work_entry.project, work_date: other_run.period + 1.day, duration: 480)
    record_synthetic_pto_treatment(period: other_run.period)
    other_revision = Payroll::ConsultantRevision.new(other_run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff: Date.current.iso8601,
      expected_digest: nil, idempotency_key: "separate-ordinary-credit")
    other_workflow = Payroll::Workflow.new(other_run)
    other_workflow.approve!(actor: accounts, stage: "accounts", expected_digest: other_revision.digest)
    other_workflow.approve!(actor: owner, stage: "final", expected_digest: other_revision.digest)
    handoffs = Payroll::IndiaHandoff.new(other_run)
    handoff = handoffs.create!(actor: owner, employment_id: employment.id, expected_digest: other_revision.digest,
      accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    handoff.payroll_india_deliveries.sole.update!(state: "sent", sent_at: Time.current)
    handoffs.record_credit!(actor: accounts, handoff_id: handoff.id, amount: "1.00", credited_on: Date.current.iso8601, reference:)
    expect(handoff.payroll_india_credits.sole.reference_digest).to eq(evidence.reference_digest)

    expect { expect(record(reference:)).to eq(evidence) }.not_to change(ActiveStorage::Blob, :count)
    evidence.receipt_blob.delete
    expect { record(reference:) }.to raise_error(Payroll::Workflow::Conflict, "Private evidence changed or is unavailable")
    expect(PayrollRazorpayReplacementCreditEvidence.sole).to eq(evidence)
    expect(readback).to have_been_requested.once
  end

  it "keeps custody unrecorded when interrupted-upload recovery wins before the final claim" do
    staged = nil
    readback = detail do
      staged = ActiveStorage::Blob.where(filename: "replacement-credit.pdf").sole
      staged.update_column(:created_at, 3.hours.ago)
      Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    end

    expect { record }.to raise_error(Payroll::Workflow::Conflict, "Private beneficiary receipt is unavailable")
    expect(ActiveStorage::Blob.exists?(staged.id)).to be(false)
    expect(staged.service.exist?(staged.key)).to be(false)
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
    expect(readback).to have_been_requested.once
  end

  it "lets payroll record a reversal while the provider read is paused and refuses stale credit", :committed_credit_evidence do
    provider_started = Queue.new
    provider_continue = Queue.new
    readback = detail do
      provider_started << true
      Timeout.timeout(20) { provider_continue.pop }
    end
    run_id = run.id
    actor_id = accounts.id
    arguments = { payout_id: original.id, preparation_reference: @preparation.reference, expected_digest: @current.digest,
                  amount:, credited_on: Date.current.iso8601, reference: "Synthetic credit before reversal" }.freeze
    blobs_before = ActiveStorage::Blob.count
    worker = Thread.new do
      file = upload_receipt
      ActiveRecord::Base.connection_pool.with_connection do
        Payroll::RazorpayReplacementCreditEvidence.new(PayrollRun.find(run_id)).record!(
          **arguments, actor: User.find(actor_id), file:)
      end
    rescue Payroll::Workflow::Conflict => error
      error
    ensure
      file&.tempfile&.close!
    end

    Timeout.timeout(20) { provider_started.pop }
    run.with_lock("FOR UPDATE NOWAIT") { @dispatch.reload.observe_provider_status!(@dispatch.provider_payout_id, "reversed") }
    provider_continue << true

    expect(Timeout.timeout(30) { worker.value }).to be_a(Payroll::Workflow::Conflict)
    expect(@dispatch.reload.status).to eq("reversed")
    expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
    expect(ActiveStorage::Blob.count).to eq(blobs_before)
    expect(readback).to have_been_requested.once
    expect(a_request(:post, /razorpay\.com/)).not_to have_been_made
  ensure
    provider_continue << true
    worker&.join(5)
  end

  it "replays retained evidence without locking payroll during the receipt read", :committed_credit_evidence do
    readback = detail
    evidence = record
    receipt_blob = evidence.receipt_blob
    run_id = run.id
    lock_acquired = false
    allow(receipt_blob.service).to receive(:download).and_wrap_original do |download, key, &block|
      if key == receipt_blob.key
        worker = Thread.new do
          PayrollRun.with_connection do
            PayrollRun.find(run_id).with_lock("FOR UPDATE NOWAIT") { true }
          end
        rescue ActiveRecord::LockWaitTimeout
          false
        end
        lock_acquired = Timeout.timeout(20) { worker.value }
      end
      download.call(key, &block)
    end

    expect(record).to eq(evidence)
    expect(lock_acquired).to be(true)
    expect(readback).to have_been_requested.once
  end

  it "commits one receipt and reads the provider once for concurrent identical commands", :committed_credit_evidence do
    readback = detail
    start = Queue.new
    ready = Queue.new
    arguments = { payout_id: original.id, preparation_reference: @preparation.reference, expected_digest: @current.digest,
                  amount:, credited_on: Date.current.iso8601, reference: "Concurrent synthetic replacement credit" }.freeze
    run_id = run.id
    actor_id = accounts.id
    blobs_before = ActiveStorage::Blob.count
    workers = 2.times.map do
      Thread.new do
        file = upload_receipt
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          Timeout.timeout(30) { start.pop }
          Payroll::RazorpayReplacementCreditEvidence.new(PayrollRun.find(run_id)).record!(
            **arguments, actor: User.find(actor_id), file:).id
        end
      ensure
        file&.tempfile&.close!
      end
    end
    Timeout.timeout(30) { 2.times { ready.pop } }
    2.times { start << true }

    stored = Timeout.timeout(40) { workers.map(&:value) }
    expect(stored).to eq([PayrollRazorpayReplacementCreditEvidence.sole.id] * 2)
    expect(readback).to have_been_requested.once
    expect(ActiveStorage::Blob.count).to eq(blobs_before + 1)
  ensure
    workers&.each { |worker_thread| worker_thread.join(5) }
  end
end
