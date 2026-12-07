# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Razorpay payroll recovery evidence API", type: :request do
  before do |example|
    next unless example.metadata[:committed_replacement]

    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  include_context "approved mercury consultant payroll"

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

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
  let(:payout) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
      consultant_compensation: compensation, prepared_by: owner, submitted_by: owner,
      amount_minor: revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"), payout_status: "failed",
      bank_details_digest: synthetic_india_bank_digest, account_mask: "9012", idempotency_key: SecureRandom.uuid,
      source_context_digest: "a" * 64, validated_fund_account_id: "fa_synthetic", razorpay_payout_id: "pout_synthetic",
      submitted_at: 1.hour.ago)
  end
  let(:fixture) { Rails.root.join("spec/support/fixtures/pdf-file.pdf") }
  let(:reference) { "Synthetic private bank reference" }
  let(:path) { "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{payout.id}/recovery_documents" }
  let(:replacement_path) { "#{path.delete_suffix("/recovery_documents")}/replacement_approval" }

  before do
    compensation
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours: "1")
  end

  def upload_evidence(workspace: company.id, to: path, **changes)
    input = {
      expected_digest: revision.digest, kind: "bank_statement", reference:, idempotency_key: "evidence-command",
      file: Rack::Test::UploadedFile.new(fixture, "application/octet-stream", original_filename: "private-bank-reference.pdf")
    }
    post to, params: { company_id: workspace, review_evidence: input.merge(changes) }
  end

  def replacement_status(expected_revision, at: replacement_path)
    get at, params: { company_id: company.id, replacement_approval: { expected_digest: expected_revision.digest } }
  end

  it "scopes known payout matching to the Owner, workspace and run, and withholds provider errors" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    PayrollRazorpayPayout.where(id: payout.id).update_all(payout_status: "unsent", razorpay_payout_id: nil,
      source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    match_path = "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{payout.id}/match_payout"
    command = { company_id: company.id, payload: { expected_digest: revision.digest, provider_payout_id: "pout_known" } }
    readback = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_known").to_return(status: 404,
      body: { error: { description: "Synthetic private provider error" } }.to_json, headers: { "Content-Type" => "application/json" })

    sign_in accounts
    post match_path, params: command
    expect(response).to have_http_status(:forbidden)

    sign_in owner
    post match_path, params: command.merge(company_id: create(:company).id)
    expect(response).to have_http_status(:conflict)
    post "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{payout.id + 1}/match_payout", params: command
    expect(response).to have_http_status(:not_found)
    expect(readback).not_to have_been_requested

    post match_path, params: command
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => "This action is blocked", "codes" => ["payout_readback_unverified"])
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(request.filtered_parameters["payload"]).to eq("[FILTERED]")
    expect(readback).to have_been_requested.once
    expect(payout.reload).to have_attributes(razorpay_payout_id: nil, released_at: nil)
    expect(payout).to be_submission_unknown
  end

  it "records only private evidence and serves it as a non-cacheable attachment" do
    sign_in accounts
    original_payout = payout.attributes
    pto = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    upload_evidence
    expect(response).to have_http_status(:created)
    document = PayrollRazorpayRecoveryDocument.sole
    expect(response.parsed_body).to eq("recovery_document" => { "id" => document.id.to_s, "kind" => "bank_statement" })
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["Location"]).to be_nil
    expect(response.body).not_to include(reference, "private-bank-reference.pdf", document.blob.key)

    get path, params: { company_id: company.id }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("can_record" => true,
      "recovery_documents" => [{ "id" => document.id.to_s, "kind" => "bank_statement" }])
    expect(response.headers["Cache-Control"]).to include("private", "no-store")

    get "#{path}/#{document.id}", params: { company_id: company.id }
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/pdf")
    expect(response.body.b).to eq(File.binread(fixture))
    expect(response.headers["Content-Disposition"]).to start_with("attachment;").and include("recovery-evidence.pdf")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["Pragma"]).to eq("no-cache")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(response.headers["Location"]).to be_nil
    expect(payout.reload.attributes).to eq(original_payout)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(pto)
    expect(PayrollConsultantInvoice.where(payroll_run: run)).to be_empty
    expect(a_request(:any, /mercury|razorpay/)).not_to have_been_made
  end

  it "replays the original document and returns conflicts for edits and an advanced revision" do
    sign_in accounts
    upload_evidence
    expect(response).to have_http_status(:created)
    original = response.parsed_body
    expect { upload_evidence }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to eq(original)

    upload_evidence(reference: "Changed private reference")
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body).to eq("errors" => "This recovery evidence command changed")
    workflow.revise!(actor: accounts, payload: revision.payroll_payload,
      expected_digest: revision.digest, idempotency_key: "later-revision")
    upload_evidence(idempotency_key: "new-evidence-command")
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body).to eq("errors" => "Payroll revision changed before recovery evidence was recorded")
    expect(PayrollRazorpayRecoveryDocument.count).to eq(1)
  end

  it "stores a bank return on its private statement and exposes only the recorded totals" do
    payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago)
    sign_in accounts
    upload_evidence
    expect(response).to have_http_status(:created)
    statement = PayrollRazorpayRecoveryDocument.sole
    return_reference = "Synthetic return line"
    body = { company_id: company.id, bank_return: { expected_digest: revision.digest, amount: "75.25",
      returned_on: Date.current.iso8601, reference: return_reference } }

    post "#{path}/#{statement.id}/bank_return", params: body

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to eq("bank_return" => { "id" => PayrollRazorpayBankReturn.sole.id.to_s, "amount_minor" => 7_525 })
    expect(response.body).not_to include(return_reference, statement.blob.key)
    expect(request.filtered_parameters["bank_return"]).to eq("[FILTERED]")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    get path, params: { company_id: company.id }
    expect(response.parsed_body.fetch("bank_return")).to eq("recorded_minor" => 7_525,
      "remaining_minor" => payout.amount_minor - 7_525, "statement_ids" => [statement.id.to_s])

    sign_in owner
    expect do
      post "#{path}/#{statement.id}/bank_return", params: body
    end.not_to change(PayrollRazorpayBankReturn, :count)
    expect(response).to have_http_status(:forbidden)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
  end

  it "denies recording and reading to users outside the assigned Accounts role" do
    sign_in accounts
    upload_evidence
    document = PayrollRazorpayRecoveryDocument.sole
    unassigned = create(:user, current_workspace: company)
    create(:employment, company:, user: unassigned, resigned_at: nil)
    unassigned.add_role(:book_keeper, company)

    [owner, unassigned].each do |actor|
      sign_in actor
      upload_evidence(idempotency_key: "forbidden-evidence")
      expect(response).to have_http_status(:forbidden)
      get path
      expect(response).to have_http_status(:forbidden)
      get "#{path}/#{document.id}"
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include(reference, "%PDF")
    end
    expect(PayrollRazorpayRecoveryDocument.count).to eq(1)
  end

  it "confirms the full return once, preserving the payout hold and keeping the review private" do
    payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago)
    original = payout.attributes
    pto = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes
    sign_in accounts
    upload_evidence
    statement = PayrollRazorpayRecoveryDocument.sole
    service = Payroll::RazorpayRecoveryEvidence.new(run)
    return_attributes = { actor: accounts, payout_id: payout.id, document_id: statement.id,
      expected_digest: revision.digest, returned_on: Date.current.iso8601 }
    first = service.record_bank_return!(**return_attributes, amount: "75.25", reference: "Partial posted return")
    review_path = "#{path.delete_suffix("/recovery_documents")}/return_review"
    reason = "Synthetic reviewer verified both posted bank entries"
    body = { company_id: company.id, return_review: { expected_digest: revision.digest, reason: } }

    post review_path, params: body
    expect(response).to have_http_status(:conflict)
    expect(PayrollRazorpayReturnReview.count).to be_zero
    get path
    expect(response.parsed_body.fetch("can_confirm_full_return")).to be(false)

    remainder = payout.amount_minor - first.amount_minor
    service.record_bank_return!(**return_attributes, amount: format("%.2f", remainder.to_d / 100), reference: "Remaining posted return")
    get path
    expect(response.parsed_body.fetch("can_confirm_full_return")).to be(true)

    sign_in owner
    post review_path, params: body
    expect(response).to have_http_status(:forbidden)
    sign_in accounts
    post review_path, params: body.deep_merge(return_review: { expected_digest: "f" * 64 })
    expect(response).to have_http_status(:conflict)
    expect(PayrollRazorpayReturnReview.count).to be_zero

    post review_path, params: body
    expect(response).to have_http_status(:created)
    review = PayrollRazorpayReturnReview.sole
    expect(response.parsed_body).to eq("return_review" => { "id" => review.id.to_s })
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(request.filtered_parameters["return_review"]).to eq("[FILTERED]")
    expect(review.attributes_before_type_cast["reason"]).not_to include(reason)
    expect(review.details.fetch("return_entries").pluck("id")).to eq([first.id, PayrollRazorpayBankReturn.last.id])
    expect(review.details.fetch("pto").sole.fetch("id")).to eq(pto.fetch("id"))
    expect do
      PayrollRazorpayReturnReview.transaction(requires_new: true) { PayrollRazorpayReturnReview.where(id: review.id).delete_all }
    end.to raise_error(ActiveRecord::StatementInvalid, /return reviews are immutable/)

    expect { post review_path, params: body }.not_to change(PayrollRazorpayReturnReview, :count)
    expect(response.parsed_body).to eq("return_review" => { "id" => review.id.to_s })
    post review_path, params: body.deep_merge(return_review: { reason: "Different review" })
    expect(response).to have_http_status(:conflict)
    get path
    expect(response.parsed_body).to include("can_confirm_full_return" => false, "return_review" => { "id" => review.id.to_s })
    expect(response.body).not_to include(reason, statement.blob.key)
    expect(payout.reload.attributes).to eq(original)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes).to eq(pto)
    expect(a_request(:any, /mercury|razorpay/)).not_to have_been_made
  end

  it "checks route ownership and the current workspace for both commands" do
    sign_in accounts
    upload_evidence
    document = PayrollRazorpayRecoveryDocument.sole
    other_run = PayrollRun.create!(company:, period: run.period.next_month, currency: run.currency,
      accounts_reviewer: accounts, final_reviewer: owner)
    mismatched_path = "/api/v1/payroll_runs/#{other_run.id}/razorpay_payouts/#{payout.id}/recovery_documents"
    upload_evidence(to: mismatched_path)
    expect(response).to have_http_status(:not_found)
    get mismatched_path
    expect(response).to have_http_status(:not_found)
    get "#{mismatched_path}/#{document.id}"
    expect(response).to have_http_status(:not_found)
    other_payout = payout.dup
    other_payout.update!(idempotency_key: SecureRandom.uuid, razorpay_payout_id: "pout_other", released_at: Time.current)
    get "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{other_payout.id}/recovery_documents/#{document.id}"
    expect(response).to have_http_status(:not_found)

    other_company = create(:company, base_currency: "INR")
    upload_evidence(workspace: other_company.id)
    expect(response).to have_http_status(:conflict)
    get "#{path}/#{document.id}", params: { company_id: other_company.id }
    expect(response).to have_http_status(:conflict)
    enable_synthetic_payroll(other_company.id)
    create(:employment, company: other_company, user: accounts, resigned_at: nil)
    accounts.add_role(:book_keeper, other_company)
    accounts.update!(current_workspace: other_company)
    sign_in accounts
    upload_evidence(workspace: other_company.id)
    expect(response).to have_http_status(:not_found)
    get path, params: { company_id: other_company.id }
    expect(response).to have_http_status(:not_found)
    get "#{path}/#{document.id}", params: { company_id: other_company.id }
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(reference, "%PDF")
    expect(PayrollRazorpayRecoveryDocument.count).to eq(1)
  end

  it "records the assigned Owner's approval for the exact newer revision without exposing recovery evidence" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago)
    held = payout.reload.attributes
    sign_in owner
    replacement_status(revision)
    expect(response.parsed_body).to eq("replacement_approval" => { "status" => "awaiting_full_return" })

    sign_in accounts
    upload_evidence
    statement = PayrollRazorpayRecoveryDocument.sole
    service = Payroll::RazorpayRecoveryEvidence.new(run)
    service.record_bank_return!(actor: accounts, payout_id: payout.id, document_id: statement.id, expected_digest: revision.digest,
      amount: format("%.2f", payout.amount_minor.to_d / 100), returned_on: Date.current.iso8601, reference: "Synthetic returned principal")
    service.confirm_full_return!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, reason: "Synthetic return verification")
    successor = workflow.revise!(actor: accounts, payload: revision.payroll_payload,
      expected_digest: revision.digest, idempotency_key: "replacement-api")
    payload = { company_id: company.id, replacement_approval: { expected_digest: successor.digest } }
    replacement_status(successor)
    expect(response).to have_http_status(:forbidden)
    post replacement_path, params: payload
    expect(response).to have_http_status(:forbidden)

    sign_in owner
    get path
    expect(response).to have_http_status(:forbidden)
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: successor.digest)
    replacement_status(successor)
    expect(response.parsed_body).to eq("replacement_approval" => { "status" => "awaiting_payroll_approvals" })
    post replacement_path, params: payload
    expect(response).to have_http_status(:conflict)
    expect(PayrollRazorpayReplacementApproval.count).to eq(0)

    workflow.approve!(actor: owner, stage: "final", expected_digest: successor.digest)
    replacement_status(revision)
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body).to eq("errors" => "Payroll revision changed before recovery evidence was recorded")
    replacement_status(successor)
    expect(response.parsed_body).to eq("replacement_approval" => { "status" => "ready", "revision_number" => successor.number })
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    post replacement_path, params: payload.deep_merge(replacement_approval: { expected_digest: revision.digest })
    expect(response).to have_http_status(:conflict)
    expect(PayrollRazorpayReplacementApproval.count).to eq(0)

    post replacement_path, params: payload
    expect(response).to have_http_status(:ok)
    approval = PayrollRazorpayReplacementApproval.sole
    recorded = { "replacement_approval" => { "id" => approval.id.to_s, "status" => "recorded", "revision_number" => successor.number } }
    expect(response.parsed_body).to eq(recorded)
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(request.filtered_parameters["replacement_approval"]).to eq("[FILTERED]")
    expect { post replacement_path, params: payload }.not_to change(PayrollRazorpayReplacementApproval, :count)
    expect(response.parsed_body).to eq(recorded)
    replacement_status(successor)
    expect(response.parsed_body).to eq(recorded)
    expect(response.body).not_to include(reference, statement.blob.key, payout.razorpay_payout_id)
    expect(approval.payroll_revision).to eq(successor)

    prepare_path = replacement_path.sub(/replacement_approval\z/, "prepare_replacement")
    prepare = payload.deep_merge(replacement_approval: { approval_id: approval.id.to_s })
    sign_in accounts
    post prepare_path, params: prepare
    expect(response).to have_http_status(:forbidden)
    sign_in owner
    post prepare_path, params: prepare.deep_merge(replacement_approval: { expected_digest: revision.digest })
    expect(response).to have_http_status(:conflict)
    expect { post prepare_path, params: prepare }.to change(PayrollRazorpayReplacementPreparation, :count).by(1)
    expect(response).to have_http_status(:ok)
    prepared = PayrollRazorpayReplacementPreparation.find_by!(replacement_approval: approval)
    expect(response.parsed_body).to eq("replacement_preparation" => { "id" => prepared.reference, "status" => "prepared" })
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(request.filtered_parameters["replacement_approval"]).to eq("[FILTERED]")
    expect { post prepare_path, params: prepare }.not_to change(PayrollRazorpayReplacementPreparation, :count)
    replacement_status(successor)
    expect(response.parsed_body).to eq(recorded.deep_merge("replacement_approval" => { "preparation_id" => prepared.reference }))
    expect(PayrollRazorpayPayout.where(payroll_run: run, released_at: nil)).to contain_exactly(payout)
    expect(payout.reload.attributes).to eq(held)
    expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
  end

  it "binds the replacement route to the active assigned Owner, workspace, and payroll run" do
    other_owner = create(:user, current_workspace: company)
    create(:employment, company:, user: other_owner, resigned_at: nil)
    other_owner.add_role(:owner, company)
    payload = { company_id: company.id, replacement_approval: { expected_digest: revision.digest } }
    sign_in other_owner
    replacement_status(revision)
    expect(response).to have_http_status(:forbidden)
    post replacement_path, params: payload
    expect(response).to have_http_status(:forbidden)

    sign_in owner
    post replacement_path, params: payload.merge(company_id: create(:company).id)
    expect(response).to have_http_status(:conflict)
    other_run = PayrollRun.create!(company:, period: run.period.next_month, currency: run.currency,
      accounts_reviewer: accounts, final_reviewer: owner)
    other_path = "/api/v1/payroll_runs/#{other_run.id}/razorpay_payouts/#{payout.id}/replacement_approval"
    replacement_status(revision, at: other_path)
    expect(response).to have_http_status(:not_found)
    post other_path, params: payload
    expect(response).to have_http_status(:not_found)
    expect(PayrollRazorpayReplacementApproval.count).to eq(0)
  end

  describe "replacement dispatch API", :committed_replacement do
    self.use_transactional_tests = false

    let(:provider) do
      create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
        settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    end
    let(:provider_url) { "https://api.razorpay.com/v1/payouts" }
    let(:dispatch_path) { replacement_path.sub(/replacement_approval\z/, "submit_replacement") }
    let(:readback_path) { replacement_path.sub(/replacement_approval\z/, "readback_replacement") }
    let(:invoice) { retain_original_invoice }
    let(:preparation) do
      PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: PayrollRazorpayPayout.source_digest(provider))
      payout.reload.update!(payout_status: "reversed", settled_at: 30.minutes.ago, validation_status: "active", name_match: "matched")
      invoice
      sign_in accounts
      upload_evidence
      service = Payroll::RazorpayRecoveryEvidence.new(run)
      service.record_bank_return!(actor: accounts, payout_id: payout.id, document_id: PayrollRazorpayRecoveryDocument.sole.id,
        expected_digest: revision.digest, amount: format("%.2f", payout.amount_minor.to_d / 100),
        returned_on: Date.current.iso8601, reference: "Synthetic returned principal")
      service.confirm_full_return!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, reason: "Synthetic return verification")
      successor = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
      approval = service.bind_replacement_revision!(actor: owner, payout_id: payout.id, expected_digest: successor.digest)
      service.prepare_replacement!(actor: owner, payout_id: payout.id, approval_id: approval.id, expected_digest: successor.digest)
    end
    let(:readback_command) { { company_id: company.id, payload: { preparation_id: preparation.reference } } }
    let(:dispatch_command) do
      readback_command.deep_merge(payload: { expected_digest: preparation.replacement_approval.payroll_revision.digest })
    end
    let(:provider_payout) do
      { id: "pout_replacement", entity: "payout", status: "processing", mode: "NEFT", purpose: "salary", amount: payout.amount_minor,
        currency: "INR", fund_account_id: payout.validated_fund_account_id, reference_id: "rep-#{preparation.reference}" }
    end

    before do
      PayrollRazorpayReplacementDispatch.with_connection do |connection|
        expect(connection.transaction_open?).to be(false)
      end
      preparation
      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("test")
    end

    def retain_original_invoice
      credit_values = Payroll::IndiaCredit.attributes(run, amount: format("%.2f", payout.amount_minor.to_d / 100),
        credited_on: Date.current.iso8601, reference: "Original credited transfer")
      credit = payout.create_bank_credit!(**credit_values, company:, actor: accounts)
      payout.update!(credit_settled_at: Time.current)
      pdf = File.open(fixture) do |file|
        ActiveStorage::Blob.create_and_upload!(io: file, filename: "original.pdf", content_type: "application/pdf")
      end
      issued = PayrollInvoicePreparation.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        actor: accounts, facts: { "mode" => "existing" }, command_digest: "a" * 64,
        idempotency_key: "retained-original", original_blob: pdf)
      PayrollConsultantInvoice.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        preparation: issued, issuer: worker, payroll_razorpay_payout: payout, pdf_blob: pdf, original_blob: pdf,
        snapshot: { "razorpay_credit_id" => credit.id }, mode: "existing", number_digest: "b" * 64,
        issued_on: Date.current, financial_year: "2026-2027")
    end

    def provider_json(body)
      { body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end

    it "submits once and reads back through GET while preserving the paid evidence" do
      credit_id = payout.bank_credit.id
      original = payout.attributes
      invoice_facts = invoice.attributes
      submit = stub_request(:post, provider_url).with(headers: { "X-Payout-Idempotency" => preparation.reference })
        .to_return(provider_json(provider_payout))
      read = stub_request(:get, "#{provider_url}/pout_replacement").with(basic_auth: [provider.key_id, provider.key_secret])
        .to_return(provider_json(provider_payout.merge(status: "processed", debit_account_number: provider.payout_account_number)))

      sign_in owner
      expect do
        post dispatch_path, params: dispatch_command
        expect(response).to have_http_status(:ok), response.body
      end.to change(PayrollRazorpayReplacementDispatch, :count).by(1)
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processing" })
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
      expect(request.filtered_parameters["payload"]).to eq("[FILTERED]")
      expect { post dispatch_path, params: dispatch_command }.not_to change(PayrollRazorpayReplacementDispatch, :count)
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processing" })
      expect(read).not_to have_been_requested

      post readback_path, params: readback_command
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processed" })
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
      expect(request.filtered_parameters["payload"]).to eq("[FILTERED]")
      post readback_path, params: readback_command
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processed" })
      expect(submit).to have_been_requested.once
      expect(read).to have_been_requested.twice
      expect(payout.reload.attributes).to eq(original)
      expect(payout.bank_credit.id).to eq(credit_id)
      expect(invoice.reload.attributes).to eq(invoice_facts)
      expect(invoice.original_blob.download).to eq(fixture.binread)
      expect(Payroll::ConsultantInvoiceDelivery.credit_review?(invoice)).to be(true)
    end

    it "advertises only the current approval when a test claim can safely resume" do
      previous = preparation.replacement_approval.payroll_revision
      claim = nil
      successor = nil
      PayrollRazorpayReplacementDispatch.transaction do
        claim = Payroll::RazorpayReplacementDispatch.new(run).submit!(actor: owner, payout_id: payout.id,
          preparation_reference: preparation.reference, expected_digest: previous.digest)
        successor = workflow.revise!(actor: accounts, payload: previous.payroll_payload, expected_digest: previous.digest,
          idempotency_key: "operator-resume")
      end
      expect(claim.reload).to be_wire_admission_pending

      sign_in owner
      replacement_status(successor)
      expect(response.parsed_body).to eq("replacement_approval" => { "status" => "awaiting_payroll_approvals" })
      workflow.approve!(actor: accounts, stage: "accounts", expected_digest: successor.digest)
      workflow.approve!(actor: owner, stage: "final", expected_digest: successor.digest)
      replacement_status(successor)
      expect(response.parsed_body.fetch("replacement_approval")).to include("status" => "ready",
        "revision_number" => successor.number, "preparation_id" => preparation.reference)

      post replacement_path, params: { company_id: company.id, replacement_approval: { expected_digest: successor.digest } }
      expect(response.parsed_body.fetch("replacement_approval")).to include("status" => "recorded",
        "revision_number" => successor.number, "preparation_id" => preparation.reference, "can_resume" => true)
      expect(a_request(:any, /razorpay\.com/)).not_to have_been_made

      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("live")
      replacement_status(successor)
      expect(response.parsed_body.fetch("replacement_approval")["can_resume"]).not_to be(true)
      post dispatch_path, params: dispatch_command.deep_merge(payload: { expected_digest: successor.digest })
      expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
      expect(claim.reload).to be_wire_admission_pending
    end

    it "keeps a legacy claim held when another revision is approved" do
      service = Payroll::RazorpayReplacementDispatch.new(run)
      payload = service.send(:payout_payload, preparation, payout, provider)
      claim = PayrollRazorpayReplacementDispatch.create!(preparation:, claimed_by: owner, amount_minor: payout.amount_minor,
        fund_account_id: payout.validated_fund_account_id, source_context_digest: payout.source_context_digest,
        payload_digest: service.send(:payload_digest, payload), claimed_at: Time.current)
      previous = preparation.replacement_approval.payroll_revision
      successor = approve_revision(payload: previous.payroll_payload, parent: previous.digest)

      sign_in owner
      replacement_status(successor)
      expect(response.parsed_body.fetch("replacement_approval")).to include("status" => "recorded",
        "revision_number" => previous.number, "preparation_id" => preparation.reference)
      expect(response.parsed_body.fetch("replacement_approval")["can_resume"]).not_to be(true)
      expect(claim).not_to be_wire_admission_enabled
      expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
    end

    it "requires the assigned Owner, workspace, and exact preparation on both actions" do
      sign_in accounts
      post dispatch_path, params: dispatch_command
      expect(response).to have_http_status(:forbidden)
      post readback_path, params: readback_command
      expect(response).to have_http_status(:forbidden)

      sign_in owner
      wrong_workspace = create(:company).id
      post dispatch_path, params: dispatch_command.merge(company_id: wrong_workspace)
      expect(response).to have_http_status(:conflict)
      post readback_path, params: readback_command.merge(company_id: wrong_workspace)
      expect(response).to have_http_status(:conflict)
      post dispatch_path, params: dispatch_command.deep_merge(payload: { expected_digest: revision.digest })
      expect(response).to have_http_status(:conflict)
      wrong_reference = SecureRandom.uuid
      post dispatch_path, params: dispatch_command.deep_merge(payload: { preparation_id: wrong_reference })
      expect(response).to have_http_status(:conflict)
      post readback_path, params: readback_command.deep_merge(payload: { preparation_id: wrong_reference })
      expect(response).to have_http_status(:conflict)
      post dispatch_path, params: { company_id: company.id }
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("errors" => "Provide the payload field")
      expect(PayrollRazorpayReplacementDispatch.count).to eq(0)
      expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
    end

    describe "successor credit", :replacement_credit_api do
      let(:credit_path) { replacement_path.sub(/replacement_approval\z/, "replacement_credit") }
      let(:credit_reference) { "Synthetic private successor receipt" }
      let(:claim) do
        dispatch = PayrollRazorpayReplacementDispatch.create!(preparation:, claimed_by: owner, amount_minor: payout.amount_minor,
          source_context_digest: payout.source_context_digest, fund_account_id: payout.validated_fund_account_id,
          payload_digest: "a" * 64, wire_admission_enabled: true, claimed_at: Time.current)
        PayrollRazorpayWireAdmission.create!(dispatch:, approval: preparation.replacement_approval, admitted_at: Time.current)
        dispatch.observe_provider_status!("pout_replacement", "processed")
        dispatch
      end

      def record_replacement_credit(url: credit_path, workspace: company.id, **changes)
        Tempfile.create(["receipt", ".pdf"]) do |receipt|
          receipt.binmode
          receipt.write(fixture.binread + "\n% Synthetic replacement credit receipt\n")
          receipt.flush
          upload = Rack::Test::UploadedFile.new(receipt.path, "application/pdf", original_filename: "private-beneficiary.pdf")
          payload = { **dispatch_command.fetch(:payload), amount: format("%.2f", payout.amount_minor.to_d / 100),
                      credited_on: Date.current.iso8601, reference: credit_reference, file: upload }.merge(changes)
          post url, params: { company_id: workspace, payload: }
        end
      end

      it "lists availability, records one private receipt over GET only, and shows a known reversal under review" do
        sign_in accounts
        get path, params: { company_id: company.id }
        expect(response.parsed_body).not_to have_key("replacement_credit")
        claim
        original = [payout, payout.bank_credit, invoice].map(&:attributes)
        read = stub_request(:get, "#{provider_url}/pout_replacement").with(basic_auth: [provider.key_id, provider.key_secret])
          .to_return(provider_json(provider_payout.merge(status: "processed", debit_account_number: provider.payout_account_number)))

        get path, params: { company_id: company.id }
        expect(response.parsed_body.fetch("replacement_credit")).to eq("status" => "ready", "preparation_id" => preparation.reference)
        expect(read).not_to have_been_requested

        expect { record_replacement_credit }.to change(PayrollRazorpayReplacementCreditEvidence, :count).by(1)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq("replacement_credit" => { "status" => "recorded" })
        evidence = PayrollRazorpayReplacementCreditEvidence.sole
        expect(response.headers["Cache-Control"]).to include("private", "no-store")
        expect(response.headers["Location"]).to be_nil
        expect(request.filtered_parameters["payload"]).to eq("[FILTERED]")
        expect(response.body).not_to include(credit_reference, evidence.receipt_blob.key, "pout_replacement", "fa_synthetic", "private-beneficiary.pdf")

        expect { record_replacement_credit }.not_to change(PayrollRazorpayReplacementCreditEvidence, :count)
        expect(response.parsed_body).to eq("replacement_credit" => { "status" => "recorded" })
        expect(read).to have_been_requested.once
        expect(a_request(:post, /razorpay\.com/)).not_to have_been_made
        expect([payout, payout.bank_credit, invoice].map { |record| record.reload.attributes }).to eq(original)

        get path, params: { company_id: company.id }
        expect(response.parsed_body.fetch("replacement_credit")).to eq("status" => "recorded")
        claim.observe_provider_status!("pout_replacement", "reversed")
        get path, params: { company_id: company.id }
        expect(response.parsed_body.fetch("replacement_credit")).to eq("status" => "under_review")
        record_replacement_credit
        expect(response).to have_http_status(:conflict)
        expect(read).to have_been_requested.once
        expect(PayrollRazorpayReplacementCreditEvidence.sole).to eq(evidence)
      end

      it "discards the private receipt when the provider refuses the authenticated payout read" do
        claim
        sign_in accounts
        retained = [payout, payout.bank_credit, invoice, claim]
        before = retained.map { |entry| entry.reload.attributes }
        blob_ids = ActiveStorage::Blob.ids
        staged = nil
        read = stub_request(:get, "#{provider_url}/pout_replacement").with(basic_auth: [provider.key_id, provider.key_secret])
          .to_return do
            staged = ActiveStorage::Blob.where.not(id: blob_ids).sole
            expect(staged.service.exist?(staged.key)).to be(true)
            provider_json(error: { description: "Synthetic private provider refusal" }).merge(status: 503)
          end

        expect { record_replacement_credit }.not_to change(ActiveStorage::Blob, :count)
        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body).to eq("errors" => "The exact test replacement payout could not be verified as processed")
        expect(read).to have_been_requested.once
        expect(staged.service.exist?(staged.key)).to be(false)
        expect(retained.map { |entry| entry.reload.attributes }).to eq(before)
        expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
        expect(a_request(:post, /razorpay\.com/)).not_to have_been_made
      end

      it "rejects unauthorized, stale, cross-run, malformed and live-source commands without a provider read" do
        claim
        sign_in owner
        get path, params: { company_id: company.id }
        expect(response).to have_http_status(:forbidden)
        record_replacement_credit
        expect(response).to have_http_status(:forbidden)

        sign_in accounts
        record_replacement_credit(workspace: company.id + 1)
        expect(response).to have_http_status(:conflict)
        other_run = PayrollRun.create!(company:, period: run.period.next_month, currency: run.currency,
          accounts_reviewer: accounts, final_reviewer: owner)
        create(:timesheet_entry, user: worker, project: work_entry.project, work_date: other_run.period + 1.day, duration: 480)
        record_synthetic_pto_treatment(period: other_run.period)
        other_revision = Payroll::ConsultantRevision.new(other_run, actor: accounts).create!(
          consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff: Date.current.iso8601,
          expected_digest: nil, idempotency_key: "other-run-credit-boundary")
        other_run_path = "payroll_runs/#{other_run.id}/"
        get path.sub("payroll_runs/#{run.id}/", other_run_path), params: { company_id: company.id }
        expect(response).to have_http_status(:not_found)
        storage = ActiveStorage::Blob.service
        allow(storage).to receive(:upload).and_call_original
        expect do
          record_replacement_credit(url: credit_path.sub("payroll_runs/#{run.id}/", other_run_path), expected_digest: other_revision.digest)
        end.not_to change(ActiveStorage::Blob, :count)
        expect(response).to have_http_status(:not_found)
        expect(storage).not_to have_received(:upload)
        record_replacement_credit(expected_digest: revision.digest)
        expect(response).to have_http_status(:conflict)
        record_replacement_credit(preparation_id: SecureRandom.uuid)
        expect(response).to have_http_status(:not_found)
        post credit_path, params: { company_id: company.id }
        expect(response).to have_http_status(:bad_request)
        record_replacement_credit(file: "not an upload")
        expect(response).to have_http_status(:unprocessable_content)

        provider.update!(key_id: "rzp_live_synthetic")
        get path, params: { company_id: company.id }
        expect(response.parsed_body.fetch("replacement_credit")).to eq("status" => "held")
        record_replacement_credit
        expect(response).to have_http_status(:conflict)
        allow(ENV).to receive(:[]).with("MIRU_PAYROLL_ENABLED").and_return("false")
        get path, params: { company_id: company.id }
        expect(response).to have_http_status(:forbidden)
        record_replacement_credit
        expect(response).to have_http_status(:forbidden)
        expect(PayrollRazorpayReplacementCreditEvidence.count).to be_zero
        expect(a_request(:any, /razorpay\.com/)).not_to have_been_made
      end
    end

    it "blocks a changed funding source and leaves an existing claim held without a provider read" do
      sign_in owner
      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return(nil)
      post dispatch_path, params: dispatch_command
      expect(response).to have_http_status(:conflict)
      expect(PayrollRazorpayReplacementDispatch.count).to eq(0)
      expect(a_request(:any, /razorpay\.com/)).not_to have_been_made

      allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("test")
      submit = stub_request(:post, provider_url).to_return(provider_json(provider_payout))
      post dispatch_path, params: dispatch_command
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processing" })
      provider.update!(payout_account_number: "123456780")

      post dispatch_path, params: dispatch_command
      expect(response).to have_http_status(:conflict)
      post readback_path, params: readback_command
      expect(response.parsed_body).to eq("replacement_dispatch" => { "status" => "processing" })
      expect(submit).to have_been_requested.once
      expect(a_request(:get, /razorpay\.com/)).not_to have_been_made
    end
  end

  it "rejects a missing upload and filters the private command root from request logs" do
    sign_in accounts
    post path, params: { company_id: company.id }
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq("errors" => "Provide recovery evidence in the review_evidence field")

    upload_evidence(file: nil)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).not_to include(reference)
    expect(PayrollRazorpayRecoveryDocument.count).to eq(0)
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    expect(filter.filter("review_evidence" => { "reference" => reference })).to eq("review_evidence" => "[FILTERED]")

    sign_in owner
    post replacement_path, params: { company_id: company.id }
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body).to eq("errors" => "Provide the replacement_approval field")
  end

  it "withholds attachment bytes when a CLI session is revoked during the read" do
    sign_in accounts
    upload_evidence
    document = PayrollRazorpayRecoveryDocument.sole
    sign_out accounts
    session, token = CliSession.issue_for(user: accounts, company:)
    allow_any_instance_of(Payroll::RazorpayRecoveryEvidence).to receive(:read!).and_wrap_original do |original, **arguments|
      original.call(**arguments).tap { session.revoke! }
    end

    get "#{path}/#{document.id}", headers: cli_auth_headers(token)
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include(reference, "%PDF")
    expect(response.headers["Content-Disposition"]).to be_nil
  end
end
