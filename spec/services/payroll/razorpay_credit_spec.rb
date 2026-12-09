# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::RazorpayCredit do
  include_context "approved mercury consultant payroll"

  let(:service) { described_class.new(run) }
  let(:unpaid_hours) { "0" }
  let(:provider) do
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_fixture", key_secret: "synthetic-key", payout_account_number: "2323230003049615",
                  webhook_secret: "fixture-webhook" })
  end
  let(:revision) do
    prepared = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, expense_ids: [claim.id], acknowledged: true }],
      cutoff: Date.current.iso8601, expected_digest: nil, idempotency_key: "credit-revision")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: prepared.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: prepared.digest)
    prepared
  end
  let(:compensation) do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: run.period, monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India funding")
  end
  let(:claim) do
    create(:expense, company:, user: worker, amount: 5_000, currency: "INR", date: Date.new(2026, 11, 2),
      status: :approved, approved_at: 1.minute.ago).tap do |expense|
      expense.receipts.attach(io: File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")),
        filename: "synthetic-receipt.pdf", content_type: "application/pdf")
    end
  end
  let(:payout) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
      consultant_compensation: compensation, prepared_by: owner, amount_minor: revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"),
      bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012", idempotency_key: SecureRandom.uuid,
      validated_fund_account_id: "fa_synthetic", source_context_digest: PayrollRazorpayPayout.source_digest(provider),
      submitted_at: 1.hour.ago, settled_at: 30.minutes.ago, payout_status: "processed", razorpay_payout_id: "pout_synthetic")
  end

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    compensation
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours:)
  end

  def record(**options)
    defaults = { actor: accounts, payout_id: payout.id, expected_digest: revision.digest,
                 amount: format("%.2f", BigDecimal(payout.amount_minor) / 100), credited_on: Date.current.iso8601,
                 reference: "Fixture credited transfer" }
    service.record!(**defaults.merge(options))
  end

  context "when replacing a payout that never credited the beneficiary" do
    let(:salary) { Payroll::RazorpaySalary.new(run) }
    let(:client) { instance_double(PaymentProviders::RazorpayClient) }

    before do
      provider
      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("live")
      allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
      allow(client).to receive(:validate_bank_account).and_return({ "id" => "fav_synthetic", "entity" => "fund_account.validation",
        "status" => "completed", "validation_results" => { "account_status" => "active", "registered_name" => "Synthetic Consultant" },
        "fund_account" => { "id" => "fa_synthetic" } })
    end

    def validate_salary(approved)
      salary.validate!(actor: owner, employment_id: employment.id, expected_digest: approved.digest)
    end

    def submit_salary(payout, approved)
      salary.submit!(actor: owner, payout_id: payout.id, expected_digest: approved.digest)
    end

    def payout_response(payout, id:, status:)
      { "id" => id, "status" => status, "currency" => "INR", "amount" => payout.amount_minor,
        "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic", "mode" => "NEFT", "purpose" => "salary" }
    end

    def expense_reservation
      PayrollExpenseReservation.active.find_by!(payroll_run: run, expense: claim)
    end

    def settle_replacement(replacement, approved)
      allow(client).to receive(:create_bank_payout).and_return(payout_response(replacement, id: "pout_replacement", status: "processed"))
      expect(submit_salary(replacement, approved).payout_status).to eq("processed")
      credit = { actor: accounts, payout_id: replacement.id, expected_digest: approved.digest, credited_on: Date.current.iso8601,
                 amount: format("%.2f", BigDecimal(replacement.amount_minor) / 100), reference: "Synthetic replacement credit" }
      first = service.record!(**credit)
      expect(service.record!(**credit)).to eq(first)
      expect(replacement.reload.bank_credit_status).to eq("confirmed")
      expect(expense_reservation).to have_attributes(payroll_revision: approved, settled_at: be_present)
      expect(claim.reload).to be_paid
    end

    it "requires a fresh approval when a later rejection leaves an older reimbursement reservation" do
      original = validate_salary(revision)
      allow(client).to receive(:create_bank_payout).and_return(payout_response(original, id: "pout_original", status: "pending"))
      expect(submit_salary(original, revision).payout_status).to eq("pending")
      carried = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
      expect(expense_reservation.payroll_revision).to eq(revision)
      expect(salary.review(actor: owner)[:lines].first.fetch("blockers")).not_to include("reimbursement_reservation_revision_changed")

      allow(client).to receive(:fetch_bank_payout).with("pout_original").and_return(payout_response(original, id: "pout_original", status: "rejected"))
      expect(salary.refresh!(actor: owner, payout_id: original.id, expected_digest: carried.digest).payout_status).to eq("rejected")
      expect { validate_salary(carried) }.to raise_error(Payroll::MercuryPayment::Blocked, /reimbursement_reservation_revision_changed/)
      expect(salary.review(actor: owner)[:lines].first.fetch("blockers")).to include("reimbursement_reservation_revision_changed")
      expect(original.reload.released_at).to be_nil
      expect(client).to have_received(:create_bank_payout).once

      approved = approve_revision(payload: carried.payroll_payload, parent: carried.digest)
      expect(expense_reservation.payroll_revision).to eq(approved)
      settle_replacement(validate_salary(approved), approved)
      expect(original.reload).to have_attributes(payout_status: "rejected", released_at: be_present)
    end

    context "with a PTO recovery and a confirmed pre-connection failure" do
      let(:unpaid_hours) { "1" }

      it "reserves reimbursement and PTO on the newly approved revision before replacing the unsent payout" do
        original = validate_salary(revision)
        allow(client).to receive(:create_bank_payout).and_raise(PaymentProviders::RazorpayClient::NotSent)
        expect(submit_salary(original, revision)).to have_attributes(submitted_at: nil, dispatch_payload_digest: be_present,
          failure_code: "razorpay_payout_not_sent")
        original_pto = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
        expect(original_pto.payroll_revision).to eq(revision)

        approved = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
        expect(expense_reservation.payroll_revision).to eq(approved)
        recovery = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
        expect(recovery).to have_attributes(payroll_revision: approved, kind: "reserved")
        expect(recovery.previous_recovery).to have_attributes(kind: "released", previous_recovery_id: original_pto.id)

        settle_replacement(validate_salary(approved), approved)
        expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(payroll_revision: approved, kind: "settled")
        expect(original.reload).to have_attributes(released_at: be_present, razorpay_payout_id: nil)
      end
    end
  end

  it "settles the approved claim on one immutable credit and returns the same evidence on replay" do
    expect(payout.bank_credit_status).to eq("awaiting_confirmation")
    expect(claim.reload).not_to be_paid

    credit = record
    expect(payout.reload.bank_credit_status).to eq("confirmed")
    expect(claim.reload).to be_paid
    expect(credit).to have_attributes(company_id: company.id, actor_id: accounts.id, amount_minor: payout.amount_minor)
    expect(credit.attributes_before_type_cast["reference"]).not_to include("FIXTURECREDITEDTRANSFER")
    expect(credit.serializable_hash).not_to have_key("reference")
    expect(record(reference: "fixturecreditedtransfer")).to eq(credit)
    expect { record(reference: "another transfer") }.to raise_error(Payroll::Workflow::Conflict, /recorded transfer/)
    expect(PayrollIndiaCredit.where(payroll_razorpay_payout: payout).count).to eq(1)
  end

  it "retains actual bank evidence and permits an exact retry after a changed reservation is reconciled" do
    payout
    reservation = PayrollExpenseReservation.active.find_by!(expense: claim)
    reservation.update!(released_at: Time.current)

    credit = record
    expect(payout.reload.bank_credit_status).to eq("settlement_review")
    expect(claim.reload).not_to be_paid

    reservation.update!(released_at: nil)
    expect(record).to eq(credit)
    expect(payout.reload.bank_credit_status).to eq("confirmed")
    expect(claim.reload).to be_paid
  end

  it "requires assigned current Accounts, current revision, exact credit, and the processed live funding source" do
    expect { record(actor: owner) }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect { record(expected_digest: "stale") }.to raise_error(Payroll::Workflow::Conflict)
    expect { record(amount: "1.00") }.to raise_error(Payroll::MercuryPayment::Blocked, /credit_amount_mismatch/)
    payout.update!(payout_status: "processing")
    expect { record }.to raise_error(Payroll::MercuryPayment::Blocked, /credit_payout_not_processed/)
    provider.update!(settings: provider.settings.merge("key_id" => "rzp_test_fixture"))
    payout.update!(payout_status: "processed")
    expect { record }.to raise_error(Payroll::MercuryPayment::Blocked, /razorpay_credit_requires_live_source/)
    expect(PayrollIndiaCredit.where(payroll_razorpay_payout: payout)).to be_empty
    expect(claim.reload).not_to be_paid
  end

  it "rejects a reference already recorded by an India handoff" do
    india = Payroll::IndiaHandoff.new(run)
    handoff = india.create!(actor: owner, employment_id: employment.id, expected_digest: revision.digest,
      accounts_email: "synthetic-accounts@example.test", bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    handoff.payroll_india_deliveries.last.update!(state: "sent", sent_at: Time.current)
    india.record_credit!(actor: accounts, handoff_id: handoff.id, amount: "1000.00", credited_on: Date.current.iso8601,
      reference: "Fixture credited transfer")

    expect { record }.to raise_error(Payroll::Workflow::Conflict, /recorded transfer/)
    expect(PayrollIndiaCredit.where(payroll_razorpay_payout: payout)).to be_empty
    expect(claim.reload).not_to be_paid
  end

  context "with a reserved unpaid absence" do
    let(:unpaid_hours) { "8" }

    it "records the full-credit PTO recovery and accepts a signed reversal after a funding account change" do
      payout
      reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, kind: "reserved")
      saved_credit = record
      expect(PayrollPtoRecovery.heads.find_by!(previous_recovery: reservation).kind).to eq("settled")
      entity = { id: payout.razorpay_payout_id, reference_id: payout.provider_reference, amount: payout.amount_minor,
                 fund_account_id: payout.validated_fund_account_id, currency: "INR", mode: "NEFT", purpose: "salary" }
      payload = JSON.generate(event: "payout.reversed", payload: { payout: { entity: } })
      signature = OpenSSL::HMAC.hexdigest("SHA256", provider.webhook_secret, payload)
      provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049620"))
      expect(payout.source_matches?(provider)).to be(false)

      2.times do
        expect(PaymentProviders::RazorpayPayoutWebhookFulfillment.new(payload:, signature:).process).to be(true)
      end
      expect(payout.reload.bank_credit_status).to eq("reversed_review")
      expect(payout).not_to be_retryable
      expect(payout.bank_credit).to eq(saved_credit)
      expect(PayrollPtoRecovery.heads.where(payroll_run: run).sole.kind).to eq("returned_review")
      expect(claim.reload).to be_paid

      original = payout.attributes
      paid_expense = claim.attributes
      expense_reservation = PayrollExpenseReservation.active.find_by!(expense: claim)
      pto = PayrollPtoRecovery.heads.where(payroll_run: run).sole
      recovery = Payroll::RazorpayRecoveryEvidence.new(run)
      upload = Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf")
      file = ActionDispatch::Http::UploadedFile.new(tempfile: upload.tempfile, filename: "return.pdf", type: "application/pdf")
      statement = recovery.record!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest,
        kind: "bank_statement", reference: "Synthetic statement", idempotency_key: "reversal-statement", file:)
      recovery.record_bank_return!(actor: accounts, payout_id: payout.id, document_id: statement.id, expected_digest: revision.digest,
        amount: format("%.2f", payout.amount_minor.to_d / 100), returned_on: Date.current.iso8601, reference: "Verified return")

      review = recovery.confirm_full_return!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, reason: "Matched original credit")

      expect(review.details.fetch("credit")).to include("id" => saved_credit.id)
      expect(review.details.fetch("expenses").sole).to include("id" => expense_reservation.id, "expense_id" => claim.id)
      expect(review.details.fetch("pto").sole).to include("id" => pto.id, "kind" => "returned_review")
      successor = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
      replacement = recovery.bind_replacement_revision!(actor: owner, payout_id: payout.id, expected_digest: successor.digest)
      expect(replacement).to have_attributes(return_review: review, payroll_revision: successor)
      expect(claim.reload.attributes).to eq(paid_expense)
      expect(expense_reservation.reload).to have_attributes(payroll_revision: revision, released_at: nil, settled_at: be_present)
      expect(PayrollPtoRecovery.heads.where(payroll_run: run).sole).to eq(pto)
      expect(payout.reload.attributes).to eq(original)
      expect(payout.bank_credit).to eq(saved_credit)

      command = { actor: owner, payout_id: payout.id, approval_id: replacement.id, expected_digest: successor.digest }
      expect { recovery.prepare_replacement!(**command) }.to raise_error(Payroll::Workflow::Conflict, /funding source/)
      provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049615"))
      expect { recovery.prepare_replacement!(**command.merge(actor: accounts)) }.to raise_error(Payroll::Workflow::NotAuthorized)
      expect { recovery.prepare_replacement!(**command.merge(approval_id: replacement.id + 1)) }
        .to raise_error(Payroll::Workflow::Conflict, /replacement approval/)

      expect(PaymentProviders::RazorpayClient).not_to receive(:new)
      prepared = recovery.prepare_replacement!(**command)
      expect(prepared).to have_attributes(original_payout: payout, replacement_approval: replacement, prepared_by: owner)
      expect(prepared.reference).not_to eq(payout.provider_reference)
      expect(recovery.prepare_replacement!(**command)).to eq(prepared)
      expect(PayrollRazorpayPayout.where(payroll_run: run, released_at: nil)).to contain_exactly(payout)
      expect { Payroll::RazorpaySalary.new(run).submit!(actor: owner, payout_id: prepared.reference, expected_digest: successor.digest) }
        .to raise_error(Payroll::MercuryPayment::Blocked, /payout_id_invalid/)
      expect do
        PayrollRazorpayReplacementPreparation.transaction(requires_new: true) do
          PayrollRazorpayReplacementPreparation.where(id: prepared.id).update_all(reference: SecureRandom.uuid)
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /preparations are immutable/)
      expect do
        PayrollRazorpayPayout.transaction(requires_new: true) do
          PayrollRazorpayPayout.where(id: payout.id).update_all(released_at: Time.current)
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /original Razorpay payout remains held/)
      expect(payout.reload.attributes).to eq(original)
      expect(claim.reload.attributes).to eq(paid_expense)
      expect(PayrollPtoRecovery.heads.where(payroll_run: run).sole).to eq(pto)
    end
  end
end
