# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Razorpay payroll recovery evidence API", type: :request do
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

  it "rejects a missing upload and filters the private command root from request logs" do
    sign_in accounts
    upload_evidence(file: nil)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).not_to include(reference)
    expect(PayrollRazorpayRecoveryDocument.count).to eq(0)
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    expect(filter.filter("review_evidence" => { "reference" => reference })).to eq("review_evidence" => "[FILTERED]")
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
