# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::RazorpayRecoveryEvidence do
  include_context "approved mercury consultant payroll"

  let(:service) { described_class.new(run) }
  let(:compensation) do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: run.period, monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India funding")
  end
  let(:revision) do
    prepared = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff: Date.current.iso8601,
      expected_digest: nil, idempotency_key: "recovery-revision")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: prepared.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: prepared.digest)
    prepared
  end
  let(:fixture) { Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf") }
  let(:upload) { ActionDispatch::Http::UploadedFile.new(tempfile: fixture.tempfile, filename: "synthetic.pdf", type: "application/pdf") }
  let(:payout) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
      consultant_compensation: compensation, prepared_by: owner, submitted_by: owner,
      amount_minor: revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"), payout_status: "failed",
      bank_details_digest: synthetic_india_bank_digest, account_mask: "9012", idempotency_key: SecureRandom.uuid,
      source_context_digest: "a" * 64, validated_fund_account_id: "fa_synthetic", razorpay_payout_id: "pout_synthetic",
      submitted_at: 1.hour.ago)
  end

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    compensation
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours: "1")
  end

  def capture(**options)
    service.record!(**{ actor: accounts, payout_id: payout.id, expected_digest: revision.digest, kind: "bank_statement",
      reference: "Synthetic private reference", idempotency_key: "evidence-command", file: upload }.merge(options))
  end

  it "captures and reads private evidence while retaining the original payout and PTO hold" do
    attributes = payout.attributes
    pto = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    document = capture
    expect(document).to have_attributes(company:, payroll_razorpay_payout: payout, payroll_revision: revision, reviewer: accounts)
    expect(document.details.fetch("payout")).to include("razorpay_payout_id" => payout.razorpay_payout_id,
      "validated_fund_account_id" => payout.validated_fund_account_id, "source_context_digest" => payout.source_context_digest,
      "original_revision_digest" => revision.digest, "amount_minor" => payout.amount_minor, "payout_status" => "failed")
    expect(document.details.fetch("file").fetch("sha256")).to eq(Digest::SHA256.file(upload.tempfile.path).hexdigest)
    expect(document.reload.attributes_before_type_cast["details"]).not_to include("Synthetic private reference")
    expect(document.serializable_hash.keys & %w[details blob_id command_digest idempotency_key]).to be_empty
    expect(document.blob.service).not_to be_public
    expect(service.read!(actor: accounts, payout_id: payout.id, document_id: document.id)).to eq(
      [File.binread(upload.tempfile.path), "application/pdf"])
    expect { capture }.not_to change(ActiveStorage::Blob, :count)
    expect(capture).to eq(document)
    expect(payout.reload.attributes).to eq(attributes)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(pto)
    expect(PayrollConsultantInvoice.where(payroll_run: run)).to be_empty
  end

  it "refuses stale or conflicting commands without replacing retained evidence" do
    expect { capture(expected_digest: "a" * 64) }.to raise_error(Payroll::Workflow::Conflict, /revision changed/)
    document = capture
    expect { capture(reference: "Conflicting receipt reference") }.to raise_error(Payroll::Workflow::Conflict, /command changed/)
    expect(PayrollRazorpayRecoveryDocument.all).to contain_exactly(document)
  end

  it "requires the assigned current-workspace Accounts reviewer for both capture and read" do
    expect { capture(actor: owner) }.to raise_error(Payroll::Workflow::NotAuthorized)
    document = capture
    expect { service.read!(actor: owner, payout_id: payout.id, document_id: document.id) }.to raise_error(Payroll::Workflow::NotAuthorized)
    accounts.update!(current_workspace: create(:company))
    expect { capture }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect { service.read!(actor: accounts, payout_id: payout.id, document_id: document.id) }.to raise_error(Payroll::Workflow::NotAuthorized)
  end

  it "refuses to capture a changed payout after upload and removes the unattached blob" do
    initial = payout
    allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling).and_wrap_original do |upload_file, io|
      upload_file.call(io)
      initial.update!(payout_status: "reversed")
    end

    expect do
      expect { capture }.to raise_error(Payroll::Workflow::Conflict, /changed while evidence/)
    end.not_to change(ActiveStorage::Blob, :count)
    expect(PayrollRazorpayRecoveryDocument.count).to be_zero
    expect(initial.reload).to have_attributes(released_at: nil, payout_status: "reversed")
  end

  it "rejects cross-company inserts and changes to persisted evidence at the database boundary" do
    document = capture
    attributes = document.attributes.except("id").merge("company_id" => create(:company).id, "idempotency_key" => "foreign")
    document_scope = PayrollRazorpayRecoveryDocument.where(id: document.id)
    expect { document.update!(kind: "provider_receipt") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect do
      PayrollRazorpayRecoveryDocument.transaction(requires_new: true) { PayrollRazorpayRecoveryDocument.insert_all!([attributes]) }
    end.to raise_error(ActiveRecord::StatementInvalid, /does not match the payout/)
    expect do
      PayrollRazorpayRecoveryDocument.transaction(requires_new: true) { document_scope.delete_all }
    end.to raise_error(ActiveRecord::StatementInvalid, /evidence is immutable/)
  end

  it "cleans up the private file if an enclosing transaction rolls back" do
    payout
    blob = nil
    PayrollRazorpayRecoveryDocument.transaction(requires_new: true) do
      blob = capture.blob
      expect(blob.service.exist?(blob.key)).to be(true)
      raise ActiveRecord::Rollback
    end

    expect(PayrollRazorpayRecoveryDocument.count).to be_zero
    expect(blob.service.exist?(blob.key)).to be(false)
  end

  context "when Accounts records a posted bank return" do
    before { payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago) }

    let(:statement) { capture }

    def record_return(**options)
      service.record_bank_return!(**{ actor: accounts, payout_id: payout.id, document_id: statement.id, expected_digest: revision.digest,
        amount: "100.25", returned_on: Date.current.iso8601, reference: "Synthetic Bank Return 1" }.merge(options))
    end

    it "records partial principal once and leaves the original payout, PTO, and replacement hold intact" do
      original = payout.attributes
      reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)

      entry = record_return
      expect(entry).to have_attributes(company:, payroll_razorpay_payout: payout, payroll_razorpay_recovery_document: statement,
        review_revision: revision, actor: accounts, amount_minor: 10_025, returned_on: Date.current)
      expect(record_return(reference: "syntheticbankreturn1")).to eq(entry)
      expect(entry.attributes_before_type_cast["reference"]).not_to include("SYNTHETICBANKRETURN1")
      expect(service.list(actor: accounts, payout_id: payout.id)).to include(
        bank_return: { recorded_minor: 10_025, remaining_minor: payout.amount_minor - 10_025, statement_ids: [statement.id.to_s] })
      expect(payout.reload.attributes).to eq(original)
      expect(PayrollRazorpayPayout.bank_activity).to include(payout)
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
    end

    it "rejects stale revisions, a changed duplicate, and totals above the original principal" do
      expect { record_return(expected_digest: "b" * 64) }.to raise_error(Payroll::Workflow::Conflict, /revision changed/)
      first_entry = record_return
      expect { record_return(amount: "100.26") }.to raise_error(Payroll::Workflow::Conflict, /return reference/)
      whole_amount = format("%.2f", payout.amount_minor.to_d / 100)
      expect do
        record_return(amount: whole_amount, reference: "Synthetic Bank Return 2")
      end.to raise_error(Payroll::Workflow::Conflict, /original payout principal/)
      expect(PayrollRazorpayBankReturn.where(payroll_razorpay_payout: payout)).to contain_exactly(first_entry)
    end

    it "requires the assigned reviewer and a bank statement captured against the reversed payout" do
      expect { record_return(actor: owner) }.to raise_error(Payroll::Workflow::NotAuthorized)
      receipt = capture(kind: "provider_receipt", idempotency_key: "provider-receipt")
      expect { record_return(document_id: receipt.id) }.to raise_error(Payroll::Workflow::Conflict, /bank statement/)
      payout.update!(payout_status: "failed")
      expect { record_return }.to raise_error(Payroll::Workflow::Conflict, /reversed payout/)
    end

    it "requires the retained bank statement bytes before recording a return" do
      blob = statement.blob
      blob.service.delete(blob.key)

      expect do
        expect { record_return }.to raise_error(Payroll::Workflow::Conflict, /Private evidence changed or is unavailable/)
      end.not_to change(PayrollRazorpayBankReturn, :count)
    end

    it "keeps a fully recorded return held and enforces the ledger at the database boundary" do
      partial = record_return
      remaining = payout.amount_minor - partial.amount_minor
      existing = record_return(amount: format("%.2f", remaining.to_d / 100), reference: "Synthetic Bank Return 2")
      expect(service.list(actor: accounts, payout_id: payout.id)).to include(
        bank_return: { recorded_minor: payout.amount_minor, remaining_minor: 0, statement_ids: [statement.id.to_s] })
      expect(payout.reload.released_at).to be_nil
      expect(PayrollRazorpayPayout.bank_activity).to include(payout)

      attributes = existing.attributes.except("id").merge("reference_digest" => "c" * 64)
      expect do
        PayrollRazorpayBankReturn.transaction(requires_new: true) do
          PayrollRazorpayBankReturn.insert_all!([attributes])
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /original payout principal/)
      expect do
        PayrollRazorpayBankReturn.transaction(requires_new: true) do
          PayrollRazorpayBankReturn.insert_all!([attributes.merge("actor_id" => owner.id)])
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /does not match the payout/)
      expect do
        PayrollRazorpayBankReturn.transaction(requires_new: true) do
          PayrollRazorpayBankReturn.where(id: existing.id).delete_all
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /returns are immutable/)
      expect(PayrollRazorpayBankReturn.count).to eq(2)
    end

    it "requires retained statement bytes and rechecks the revision after statement verification" do
      record_return(amount: format("%.2f", payout.amount_minor.to_d / 100))
      blob = statement.blob
      bytes = blob.download
      blob.service.delete(blob.key)
      confirm = -> {
        service.confirm_full_return!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, reason: "Verified bank return")
      }
      expect(&confirm).to raise_error(Payroll::Workflow::Conflict, /Private evidence changed or is unavailable/)

      blob.upload_without_unfurling(StringIO.new(bytes))
      allow(Payroll::BillingEvidence).to receive(:read_file!).and_wrap_original do |read, *arguments|
        read.call(*arguments).tap do
          workflow.revise!(actor: accounts, payload: revision.payroll_payload, expected_digest: revision.digest,
            idempotency_key: "return-review-revision-advanced")
        end
      end
      expect(&confirm).to raise_error(Payroll::Workflow::Conflict, /Payroll revision changed/)
      expect(PayrollRazorpayReturnReview.count).to be_zero
      expect(payout.reload.released_at).to be_nil
    end
  end
end
