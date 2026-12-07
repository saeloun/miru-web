# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261206210000_allow_new_razorpay_preparations_before_dispatch")

RSpec.describe Payroll::RazorpayReplacementDispatch do
  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    expect(ActiveRecord::Base.connection_pool.with_connection(&:transaction_open?)).to be(false)
  end

  include_context "approved mercury consultant payroll"

  let(:environment) { "test" }
  let(:service) { described_class.new(run) }
  let(:recovery) { Payroll::RazorpayRecoveryEvidence.new(run) }
  let(:provider) do
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_#{environment}_fixture", key_secret: "synthetic-key", payout_account_number: "2323230003049615" })
  end
  let(:compensation) do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: run.period, monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India funding")
  end
  let(:revision) do
    prepared = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff: Date.current.iso8601,
      expected_digest: nil, idempotency_key: "original-replacement-dispatch-fixture")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: prepared.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: prepared.digest)
    prepared
  end
  let(:original) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
      consultant_compensation: compensation, prepared_by: owner, submitted_by: owner,
      amount_minor: revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"),
      bank_details_digest: synthetic_india_bank_digest, account_mask: "9012", idempotency_key: SecureRandom.uuid,
      source_context_digest: PayrollRazorpayPayout.source_digest(provider), validated_fund_account_id: "fa_original",
      razorpay_payout_id: "pout_original", submitted_at: 1.hour.ago, settled_at: 30.minutes.ago,
      payout_status: "reversed", validation_status: "active", name_match: "matched")
  end
  let(:prepared) { prepare_return }
  let(:http_url) { "https://api.razorpay.com/v1/payouts" }
  let(:response) do
    { "id" => "pout_replacement", "entity" => "payout", "status" => "processing", "mode" => "NEFT", "purpose" => "salary",
      "amount" => original.amount_minor, "currency" => "INR", "fund_account_id" => original.validated_fund_account_id,
      "reference_id" => "rep-#{prepared.reference}" }
  end

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    compensation
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours: "1")
    allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return(environment)
  end

  def prepare_return
    fixture = Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf")
    file = ActionDispatch::Http::UploadedFile.new(tempfile: fixture.tempfile, filename: "return.pdf", type: "application/pdf")
    statement = recovery.record!(actor: accounts, payout_id: original.id, expected_digest: revision.digest,
      kind: "bank_statement", reference: "Synthetic statement", idempotency_key: "dispatch-statement", file:)
    recovery.record_bank_return!(actor: accounts, payout_id: original.id, document_id: statement.id, expected_digest: revision.digest,
      amount: format("%.2f", original.amount_minor.to_d / 100), returned_on: Date.current.iso8601, reference: "Verified return")
    recovery.confirm_full_return!(actor: accounts, payout_id: original.id, expected_digest: revision.digest, reason: "Verified return")
    successor = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
    approval = recovery.bind_replacement_revision!(actor: owner, payout_id: original.id, expected_digest: successor.digest)
    recovery.prepare_replacement!(actor: owner, payout_id: original.id, approval_id: approval.id, expected_digest: successor.digest)
  end

  def submit(**options)
    service.submit!(**{ actor: owner, payout_id: original.id, preparation_reference: prepared.reference,
                         expected_digest: prepared.replacement_approval.payroll_revision.digest }.merge(options))
  end

  def stub_payout
    stub_request(:post, http_url).with(headers: { "X-Payout-Idempotency" => prepared.reference }, body: {
      account_number: provider.payout_account_number, amount: original.amount_minor, currency: "INR", mode: "NEFT",
      purpose: "salary", fund_account_id: "fa_original", queue_if_low_balance: true,
      reference_id: "rep-#{prepared.reference}", narration: "Salary"
    })
  end

  it "reuses the saved identity and sends at most one payout without modifying the original" do
    credited_values = Payroll::IndiaCredit.attributes(run, amount: format("%.2f", original.amount_minor.to_d / 100),
      credited_on: Date.current.iso8601, reference: "Synthetic original credited transfer")
    credit = original.create_bank_credit!(**credited_values, company:, actor: accounts)
    original.update!(credit_settled_at: Time.current)
    request = stub_payout.to_return do
      held = PayrollRazorpayReplacementDispatch.find_by!(preparation: prepared)
      expect(held.status).to eq("submission_unknown")
      admitted_approval = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          PayrollRazorpayWireAdmission.find_by!(dispatch_id: held.id).approval_id
        end
      end.value
      expect(admitted_approval).to eq(prepared.replacement_approval_id)
      expect(submit).to eq(held)
      { body: JSON.generate(response), headers: { "Content-Type" => "application/json" } }
    end
    original_values = original.reload.attributes
    existing_returns = PayrollRazorpayBankReturn.where(payroll_razorpay_payout: original).pluck(:id)

    dispatch = submit

    expect(dispatch).to have_attributes(preparation: prepared, claimed_by: owner, status: "processing", provider_payout_id: "pout_replacement")
    expect(submit).to eq(dispatch)
    expect(request).to have_been_requested.once
    expect(original.reload.attributes).to eq(original_values)
    expect(PayrollRazorpayBankReturn.where(payroll_razorpay_payout: original).pluck(:id)).to eq(existing_returns)
    expect(PayrollRazorpayPayout.open.where(payroll_run: run)).to contain_exactly(original)
    expect(PayrollIndiaCredit.where(company:)).to contain_exactly(credit)
  end

  it "keeps an ambiguous or mismatched payout held and does not resend on retry" do
    request = stub_payout.to_timeout

    dispatch = submit

    expect(dispatch).to have_attributes(preparation: prepared, status: "submission_unknown", provider_payout_id: nil, claimed_at: be_present)
    expect(PayrollRazorpayWireAdmission.active.exists?(dispatch: dispatch)).to be(true)
    expect(submit).to eq(dispatch)
    expect(request).to have_been_requested.once
  end

  context "after a later approved revision" do
    def approve_newer_replacement
      previous = prepared.replacement_approval.payroll_revision
      successor = approve_revision(payload: previous.payroll_payload, parent: previous.digest)
      recovery.bind_replacement_revision!(actor: owner, payout_id: original.id, expected_digest: successor.digest)
    end

    def prepare(approval)
      recovery.prepare_replacement!(actor: owner, payout_id: original.id, approval_id: approval.id,
        expected_digest: approval.payroll_revision.digest)
    end

    it "allows a fresh preparation when the older one has never been claimed" do
      old_identity = prepared.attributes
      original_facts = original.reload.attributes
      approval = approve_newer_replacement

      expect { submit(expected_digest: approval.payroll_revision.digest) }.to raise_error(Payroll::Workflow::Conflict, /current payroll revision/)
      next_preparation = prepare(approval)

      expect(next_preparation).to have_attributes(replacement_approval: approval, original_payout: original)
      expect(next_preparation.reference).not_to eq(prepared.reference)
      expect(prepare(approval)).to eq(next_preparation)
      expect(prepared.reload.attributes).to eq(old_identity)
      expect(original.reload.attributes).to eq(original_facts)
      expect(PayrollRazorpayReplacementDispatch.count).to be_zero
      expect(a_request(:any, /razorpay\.com/)).not_to have_been_made

      expect do
        PayrollRazorpayReplacementDispatch.transaction do
          AllowNewRazorpayPreparationsBeforeDispatch.new.down
        end
      end.to raise_error(ActiveRecord::IrreversibleMigration, /Preserve retained Razorpay replacement preparations/)

      request = stub_request(:post, http_url).with(headers: { "X-Payout-Idempotency" => next_preparation.reference })
        .to_return(body: JSON.generate(response.merge("reference_id" => "rep-#{next_preparation.reference}")),
          headers: { "Content-Type" => "application/json" })
      claim = submit(preparation_reference: next_preparation.reference, expected_digest: approval.payroll_revision.digest)

      expect(claim).to have_attributes(preparation: next_preparation, original_payout_id: original.id, status: "processing")
      expect do
        PayrollRazorpayReplacementDispatch.transaction(requires_new: true) do
          claim.dup.tap do |duplicate|
            duplicate.assign_attributes(preparation: prepared, status: "submission_unknown", provider_payout_id: nil)
            duplicate.save!
          end
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /preparation for the current payroll revision/)
      expect(request).to have_been_requested.once
    end

    it "retains an ambiguous claim across revisions and blocks another preparation" do
      request = stub_payout.to_timeout
      claim = submit
      approval = approve_newer_replacement

      expect { prepare(approval) }.to raise_error(Payroll::Workflow::Conflict, /dispatch/)
      expect { submit(expected_digest: approval.payroll_revision.digest) }.to raise_error(Payroll::Workflow::Conflict, /current payroll revision/)
      expect do
        PayrollRazorpayReplacementPreparation.transaction(requires_new: true) do
          PayrollRazorpayReplacementPreparation.create!(original_payout: original, replacement_approval: approval,
            prepared_by: owner, reference: SecureRandom.uuid)
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /dispatch is already recorded/)
      expect(recovery.replacement_approval_status(actor: owner, payout_id: original.id, expected_digest: approval.payroll_revision.digest))
        .to include(status: "recorded", preparation_id: prepared.reference)
      expect(PayrollRazorpayReplacementPreparation.where(original_payout: original)).to contain_exactly(prepared)
      expect(claim.reload).to have_attributes(preparation: prepared, status: "submission_unknown", provider_payout_id: nil)
      expect(request).to have_been_requested.once
    end

    it "holds a legacy claim inserted after migration even if it has no wire admission" do
      payload = service.send(:payout_payload, prepared, original, provider)
      claim = PayrollRazorpayReplacementDispatch.create!(preparation: prepared, claimed_by: owner,
        amount_minor: original.amount_minor, source_context_digest: original.source_context_digest,
        fund_account_id: original.validated_fund_account_id, payload_digest: service.send(:payload_digest, payload),
        claimed_at: Time.current)
      request = stub_payout.to_return(body: JSON.generate(response), headers: { "Content-Type" => "application/json" })

      expect(claim).not_to be_wire_admission_enabled
      expect(submit).to eq(claim)
      expect do
        PayrollRazorpayWireAdmission.create!(dispatch: claim, approval: prepared.replacement_approval, admitted_at: Time.current)
      end.to raise_error(ActiveRecord::StatementInvalid, /requires an unsent claim and current approval/)
      expect do
        PayrollRazorpayReplacementDispatch.where(id: claim.id).update_all(wire_admission_enabled: true)
      end.to raise_error(ActiveRecord::StatementInvalid, /dispatch claims cannot be changed/)

      approval = approve_newer_replacement
      expect { submit(expected_digest: approval.payroll_revision.digest) }.to raise_error(Payroll::Workflow::Conflict, /current payroll revision/)
      expect(claim.reload).to have_attributes(status: "submission_unknown", provider_payout_id: nil)
      expect(PayrollRazorpayWireAdmission.exists?(dispatch: claim)).to be(false)
      expect(request).not_to have_been_requested
    end

    it "allows a newly approved revision to resume the same provably unsent claim" do
      prepared
      request = stub_payout.to_return(body: JSON.generate(response), headers: { "Content-Type" => "application/json" })
      claim = nil
      approval = nil

      PayrollRazorpayReplacementDispatch.transaction do
        claim = submit
        approval = approve_newer_replacement
      end

      expect(claim.reload).to have_attributes(preparation: prepared, status: "submission_unknown", provider_payout_id: nil)
      expect { prepare(approval) }.to raise_error(Payroll::Workflow::Conflict, /dispatch/)
      expect(request).not_to have_been_requested
      expect(PayrollRazorpayWireAdmission.exists?(dispatch: claim)).to be(false)

      approved_digest = approval.payroll_revision.digest
      expect(submit(expected_digest: approved_digest)).to eq(claim)
      expect(claim.reload).to have_attributes(status: "processing", provider_payout_id: "pout_replacement")
      expect(submit(expected_digest: approved_digest)).to eq(claim)
      admission = PayrollRazorpayWireAdmission.find_by!(dispatch: claim)
      expect(admission.approval).to eq(approval)
      expect { admission.destroy! }.to raise_error(ActiveRecord::StatementInvalid, /wire admission records cannot be changed/)
      expect(PayrollRazorpayReplacementDispatch.where(original_payout_id: original.id)).to contain_exactly(claim)
      expect(request).to have_been_requested.once
    end

    it "resumes an admitted claim after a later revision provably stopped it before the provider call" do
      prepared
      request = stub_payout.to_return(body: JSON.generate(response), headers: { "Content-Type" => "application/json" })
      newer_approval = nil
      allow(service).to receive(:transmit!).and_wrap_original do |transmit, *arguments|
        newer_approval ||= approve_newer_replacement
        transmit.call(*arguments)
      end

      claim = submit

      expect(service).to have_received(:transmit!).once
      expect(newer_approval.payroll_revision).to eq(run.current_revision)
      expect(claim.reload).to have_attributes(status: "submission_unknown", provider_payout_id: nil)
      original_admission = PayrollRazorpayWireAdmission.find_by!(dispatch: claim)
      expect(original_admission.stopped_before_wire_at).to be_present
      expect(PayrollRazorpayWireAdmission.active.exists?(dispatch: claim)).to be(false)
      expect(request).not_to have_been_requested

      expect(submit(expected_digest: newer_approval.payroll_revision.digest)).to eq(claim)
      expect(claim.reload).to have_attributes(status: "processing", provider_payout_id: "pout_replacement")
      expect(PayrollRazorpayWireAdmission.where(dispatch: claim).count).to eq(2)
      expect(PayrollRazorpayWireAdmission.active.find_by!(dispatch: claim).approval).to eq(newer_approval)
      expect(original_admission.reload.stopped_before_wire_at).to be_present
      expect(recovery.replacement_approval_status(actor: owner, payout_id: original.id,
        expected_digest: newer_approval.payroll_revision.digest)).to include(id: newer_approval.id.to_s,
          revision_number: newer_approval.payroll_revision.number, dispatch_status: "processing", can_readback: true)
      expect(request).to have_been_requested.once
    end
  end

  it "rejects a positive response with a different reference" do
    request = stub_payout.to_return(body: JSON.generate(response.merge("reference_id" => "another-attempt")),
      headers: { "Content-Type" => "application/json" })

    expect(submit).to have_attributes(status: "submission_unknown", provider_payout_id: nil)
    expect(submit).to have_attributes(status: "submission_unknown")
    expect(request).to have_been_requested.once
  end

  it "allows the same replacement after proof that the request never left Miru" do
    stub_payout.to_raise(PaymentProviders::RazorpayClient::NotSent)
    claim = submit
    admission = PayrollRazorpayWireAdmission.find_by!(dispatch: claim)
    expect(admission.stopped_before_wire_at).to be_present
    expect(claim).to be_wire_admission_pending

    stub_payout.to_return(body: response.to_json, headers: { "Content-Type" => "application/json" })
    expect(submit).to have_attributes(id: claim.id, status: "processing", provider_payout_id: "pout_replacement")
    expect(PayrollRazorpayWireAdmission.where(dispatch: claim).count).to eq(2)
    expect(original.reload.payout_status).to eq("reversed")
  end

  it "sends nothing when a caller rolls back the claim" do
    prepared
    request = stub_request(:post, http_url)

    PayrollRazorpayReplacementDispatch.transaction do
      expect(submit.status).to eq("submission_unknown")
      expect(request).not_to have_been_requested
      raise ActiveRecord::Rollback
    end

    expect(PayrollRazorpayReplacementDispatch.count).to be_zero
    expect(request).not_to have_been_requested
  end

  it "does not admit or send a claim from an open nonjoinable transaction" do
    prepared
    request = stub_request(:post, http_url)

    PayrollRazorpayReplacementDispatch.transaction(joinable: false) do
      expect(submit.status).to eq("submission_unknown")
      expect(PayrollRazorpayWireAdmission.count).to be_zero
      expect(request).not_to have_been_requested
      raise ActiveRecord::Rollback
    end

    expect(PayrollRazorpayReplacementDispatch.count).to be_zero
    expect(PayrollRazorpayWireAdmission.count).to be_zero
    expect(request).not_to have_been_requested
  end

  it "retains an unknown claim at the database boundary" do
    request = stub_payout.to_timeout
    dispatch = submit

    expect do
      PayrollRazorpayReplacementDispatch.transaction(requires_new: true) { dispatch.dup.save! }
    end.to raise_error(ActiveRecord::RecordNotUnique)
    expect do
      PayrollRazorpayReplacementDispatch.transaction(requires_new: true) do
        PayrollRazorpayReplacementDispatch.where(id: dispatch.id).delete_all
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /claims are retained/)
    expect(dispatch.reload).to have_attributes(status: "submission_unknown", original_payout_id: original.id)
    expect(request).to have_been_requested.once
  end

  it "backfills the original key without changing a retained ambiguous claim" do
    request = stub_payout.to_timeout
    dispatch = submit
    expected = dispatch.attributes
    migration = AllowNewRazorpayPreparationsBeforeDispatch.new
    PayrollRazorpayReplacementDispatch.transaction do
      migration.down
      migration.up
    end
    PayrollRazorpayReplacementDispatch.reset_column_information

    expect(dispatch.reload.attributes).to eq(expected)
    indexes = PayrollRazorpayReplacementDispatch.connection.indexes(PayrollRazorpayReplacementDispatch.table_name)
    expect(indexes).to include(have_attributes(columns: ["original_payout_id"], unique: true))
    expect(request).to have_been_requested.once
  end

  it "requires the saved preparation, assigned owner, and exact approved revision" do
    request = stub_request(:post, http_url)

    expect { submit(preparation_reference: SecureRandom.uuid) }.to raise_error(Payroll::Workflow::Conflict, /prepared/)
    expect { submit(actor: accounts) }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect { submit(expected_digest: revision.digest) }.to raise_error(Payroll::Workflow::Conflict, /revision changed/i)
    expect(PayrollRazorpayReplacementDispatch.count).to be_zero
    expect(request).not_to have_been_requested
  end

  it "requires the configured test write switch" do
    allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("live")
    request = stub_request(:post, http_url)

    expect { submit }.to raise_error(Payroll::Workflow::Conflict, /test/)
    expect(PayrollRazorpayReplacementDispatch.count).to be_zero
    expect(request).not_to have_been_requested
  end

  context "when reading back a dispatch" do
    def readback(**options)
      service.readback!(**{ actor: owner, payout_id: original.id, preparation_reference: prepared.reference }.merge(options))
    end

    def observation(status = "processing", **fields)
      response.merge("status" => status, "debit_account_number" => provider.payout_account_number).merge(fields.stringify_keys)
    end

    def json_response(value)
      { body: JSON.generate(value), headers: { "Content-Type" => "application/json" } }
    end

    def list_observations
      stub_request(:get, http_url).with(basic_auth: [provider.key_id, provider.key_secret], query: {
        account_number: provider.payout_account_number, fund_account_id: "fa_original",
        reference_id: "rep-#{prepared.reference}", count: "2"
      })
    end

    def fetch_observation
      stub_request(:get, "#{http_url}/pout_replacement").with(basic_auth: [provider.key_id, provider.key_secret])
    end

    def collection(*items, count: items.length)
      { "entity" => "collection", "count" => count, "items" => items }
    end

    def retain_synthetic_original_evidence
      payout = original
      values = Payroll::IndiaCredit.attributes(run, amount: format("%.2f", payout.amount_minor.to_d / 100),
        credited_on: Date.current.iso8601, reference: "Original credited transfer")
      credit = payout.create_bank_credit!(**values, company:, actor: accounts)
      payout.update!(credit_settled_at: Time.current)
      pdf = File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")) do |file|
        ActiveStorage::Blob.create_and_upload!(io: file, filename: "original.pdf", content_type: "application/pdf")
      end
      preparation = PayrollInvoicePreparation.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        actor: accounts, facts: { "mode" => "existing" }, command_digest: "a" * 64,
        idempotency_key: "retained-original", original_blob: pdf)
      invoice = PayrollConsultantInvoice.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        preparation:, issuer: worker, payroll_razorpay_payout: payout, pdf_blob: pdf, original_blob: pdf,
        snapshot: { "razorpay_credit_id" => credit.id }, mode: "existing", number_digest: "b" * 64,
        issued_on: Date.current, financial_year: "2026-2027")
      [credit, invoice]
    end

    it "binds an unknown claim through an authenticated unique list and exact detail without resending" do
      credit, invoice = retain_synthetic_original_evidence
      post = stub_payout.to_timeout
      claim = submit
      payout_before = original.reload.attributes
      invoice_before = invoice.attributes
      pdf_before = invoice.pdf_blob.download
      current = prepared.replacement_approval.payroll_revision
      approve_revision(payload: current.payroll_payload, parent: current.digest)
      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return(nil)
      list = list_observations.to_return(json_response(collection(observation)))
      detail = fetch_observation.to_return(json_response(observation("processed")))

      expect(readback).to eq(claim)
      expect(claim.reload).to have_attributes(status: "processed", provider_payout_id: "pout_replacement")
      expect(readback).to eq(claim)
      expect(post).to have_been_requested.once
      expect(list).to have_been_requested.once
      expect(detail).to have_been_requested.twice
      expect(original.reload.attributes).to eq(payout_before)
      expect(original.bank_credit).to eq(credit)
      expect(invoice.reload.attributes).to eq(invoice_before)
      expect(invoice.pdf_blob.download).to eq(pdf_before)
      expect(Payroll::ConsultantInvoiceDelivery.credit_review?(invoice)).to be(true)
    end

    it "advances a known identity through processed and reversal while ignoring stale and contradictory outcomes" do
      post = stub_payout.to_return(json_response(response))
      claim = submit
      list = list_observations
      detail = fetch_observation.to_return(*%w[processed processing failed reversed processed rejected reversed].map do |status|
        json_response(observation(status))
      end)

      expect(Array.new(7) { readback.status }).to eq(%w[processed processed processed reversed reversed reversed reversed])
      expect(claim.reload).to have_attributes(status: "reversed", provider_payout_id: "pout_replacement")
      expect(list).not_to have_been_requested
      expect(detail).to have_been_requested.times(7)
      expect(post).to have_been_requested.once
      expect do
        PayrollRazorpayReplacementDispatch.transaction(requires_new: true) do
          PayrollRazorpayReplacementDispatch.where(id: claim.id).update_all(status: "processed")
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /status cannot move/)
    end

    it "retains the unknown outcome on incomplete, ambiguous, contradictory, or mismatched evidence" do
      post = stub_payout.to_timeout
      claim = submit
      list = list_observations.to_return(*[
        collection, collection(observation, count: 2), collection(observation, observation(id: "pout_other")),
        collection(observation(reference_id: "wrong")), collection(observation("rejected")),
        collection(observation), collection(observation), collection(observation), collection(observation),
        collection(observation), collection(observation)
      ].map { |body| json_response(body) })
      detail = fetch_observation.to_return(*[
        observation("processed"), observation(id: "pout_other"), observation(debit_account_number: "9999900000000000"),
        observation(fund_account_id: "fa_other"), observation(currency: "USD"), observation(amount: 100),
        observation(purpose: "refund")
      ].map { |body| json_response(body) })

      expect(Array.new(11) { readback.status }.uniq).to eq(["submission_unknown"])
      expect(claim.reload.provider_payout_id).to be_nil
      expect(list).to have_been_requested.times(11)
      expect(detail).to have_been_requested.times(7)
      expect(post).to have_been_requested.once
    end

    it "makes no GET after a source change or an unauthorized or mismatched preparation request" do
      list = list_observations
      detail = fetch_observation
      another_run = PayrollRun.create!(company:, period: run.period.prev_month, currency: "INR",
        accounts_reviewer: accounts, final_reviewer: owner)

      expect { readback }.to raise_error(ActiveRecord::RecordNotFound)
      post = stub_payout.to_timeout
      claim = submit
      expect { readback(actor: accounts) }.to raise_error(Payroll::Workflow::NotAuthorized)
      expect { readback(preparation_reference: SecureRandom.uuid) }.to raise_error(Payroll::Workflow::Conflict, /prepared/)
      expect do
        described_class.new(another_run).readback!(actor: owner, payout_id: original.id, preparation_reference: prepared.reference)
      end.to raise_error(ActiveRecord::RecordNotFound)
      owner.update!(current_workspace: create(:company))
      expect { readback }.to raise_error(Payroll::Workflow::NotAuthorized)
      owner.update!(current_workspace: company)
      provider.update!(settings: provider.settings.merge("payout_account_number" => "2323230003049620"))
      expect(readback).to eq(claim)
      expect(claim.reload.status).to eq("submission_unknown")
      expect(list).not_to have_been_requested
      expect(detail).not_to have_been_requested
      expect(post).to have_been_requested.once
    end
  end

  context "when the approved original used the live provider" do
    let(:environment) { "live" }

    it "keeps the live preparation local with no claim or provider request" do
      request = stub_request(:post, http_url)

      expect { submit }.to raise_error(Payroll::Workflow::Conflict, /test/)
      expect(PayrollRazorpayReplacementDispatch.count).to be_zero
      expect(request).not_to have_been_requested
    end
  end
end
