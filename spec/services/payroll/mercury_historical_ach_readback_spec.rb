# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryUsdPayment do
  before(:example, :committed_ach_invoice) do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  include_context "approved mercury USD consultant payroll"

  let(:service) { described_class.new(run) }
  let(:unpaid_hours) { "1" }
  let(:change_source_in_setup) { true }
  let(:replacement_account_id) { "66666666-6666-4666-8666-666666666666" }
  let(:replacement_token) { "secret-token:mercury_sandbox_replacement" }
  let(:authorization) { { "Authorization" => "Bearer #{replacement_token}" } }
  let(:settled_at) { 2.days.ago }
  let(:request_url) { "#{mercury_base}/request-send-money/#{request_id}" }
  let(:transaction_url) { "#{mercury_base}/account/#{account_id}/transactions" }
  let(:amount) { @payout.amount_minor.to_d / 100 }
  let(:approved_request) { mercury_request("paymentMethod" => "ach", "amount" => amount.to_f, "status" => "approved") }
  let(:original_transaction) { mercury_transaction("status" => "reversed", "amount" => -amount.to_f) }
  let(:settled_pto) { PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:) }

  before do
    record_synthetic_pto_treatment(unpaid_hours:) if unpaid_hours
    approve_usd_revision
    stub_ach_recipient
    @payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    @payout.update!(created_at: 3.days.ago, provider_request_id: request_id, provider_transaction_id: original_transaction.fetch("id"),
      request_status: "approved", payout_status: "sent", transaction_status: "sent", settled_at:)
    Payroll::PtoRecovery.settle!(run, employment.id)
    change_verified_source if change_source_in_setup
    WebMock.reset_executed_requests!
  end

  def change_verified_source(environment: "sandbox", verified: true)
    source = PayrollMercuryConnection.find_by!(company:)
    source.update!(environment:, source_account_id: replacement_account_id, api_token: replacement_token)
    source.update!(verified_at: Time.current, verified_version: source.credential_version, verified_by: owner) if verified
  end

  def stub_original_request(body = approved_request, status: 200)
    stub_request(:get, request_url).with(headers: authorization).to_return(mercury_json(body, status:))
  end

  def stub_original_transactions(entries = [original_transaction], total: entries.size, status: 200)
    query = { "limit" => "50", "requestId" => request_id, "start" => (@payout.created_at - 1.day).iso8601 }
    stub_request(:get, transaction_url).with(query:, headers: authorization)
      .to_return(mercury_json({ "total" => total, "transactions" => entries }, status:))
  end

  def refresh(actor: owner)
    service.refresh!(actor:, payout_id: @payout.id)
  end

  it "verifies the original ACH through the same environment, preserving settlement and reopening PTO once" do
    request = stub_original_request
    transactions = stub_original_transactions
    prior_pto = settled_pto
    expect(prior_pto.kind).to eq("settled")

    expect { refresh(actor: accounts) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(@payout.reload).to have_attributes(source_account_id: account_id, provider_request_id: request_id,
      provider_transaction_id: original_transaction.fetch("id"), request_status: "approved", payout_status: "reversed",
      transaction_status: "reversed", settled_at:, released_at: nil)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
      kind: "returned_review", payroll_revision_id: prior_pto.payroll_revision_id, previous_recovery_id: prior_pto.id)

    expect { refresh }.not_to change(PayrollPtoRecovery, :count)
    expect(request).to have_been_requested.twice
    expect(transactions).to have_been_requested.twice
    expect(a_request(:post, %r{mercury\.com})).not_to have_been_made
  end

  context "with an issued ACH invoice", :committed_ach_invoice do
    let(:unpaid_hours) { nil }
    let(:change_source_in_setup) { false }

    it "holds delivery and preserves issuance after a verified historical reversal" do
      fixture = Rails.root.join("spec/support/fixtures/pdf-file.pdf")
      upload = Rack::Test::UploadedFile.new(fixture, "application/pdf")
      file = ActionDispatch::Http::UploadedFile.new(tempfile: upload.tempfile, filename: "synthetic.pdf", type: "application/pdf")
      facts = { "mode" => "existing", "timing" => "existing_invoice", "original_date" => "2026-11-30",
                "billed_entity" => { "name" => legal_name, "address" => "1 Fictional Street", "country" => "US", "tax_identifier" => "",
                                     "tax_reason" => "Synthetic not applicable" },
                "document_kind" => "consultant_invoice", "treatment" => "manual_reviewed", "treatment_reason" => "Synthetic reviewed invoice",
                "financial_year" => "2026-2027", "series" => "SYN", "number" => "1", "existing_invoice_considered" => true,
                "accounts_destination_confirmed" => true, "tax_lines" => [] }
      Payroll::ConsultantInvoicePreparation.new(run, actor: accounts).record!(employment_id: employment.id, facts:, original_pdf: file,
        expected_revision_digest: run.current_revision.digest, expected_preparation_id: "", idempotency_key: "historical-ach-invoice")
      allow_any_instance_of(Payroll::ConsultantInvoicePdf).to receive(:render).and_return(File.binread(fixture))
      invoice = Payroll::ConsultantInvoiceIssue.new(run, employment_id: employment.id).issue!
      delivery = Payroll::ConsultantInvoiceDelivery
      expect(invoice).to have_attributes(payroll_mercury_usd_payout_id: @payout.id)
      expect(delivery.credit_review?(invoice)).to be(false)
      issued = invoice.attributes
      paid_pdf = delivery.pdf_bytes(invoice, kind: :paid)
      attempt = invoice.payroll_consultant_invoice_deliveries.sole
      expect(attempt.state).to eq("queued")

      account = mercury_account("id" => replacement_account_id)
      stub_request(:get, "#{mercury_base}/account/#{replacement_account_id}").with(headers: authorization).to_return(mercury_json(account))
      stub_request(:get, "#{mercury_base}/accounts?limit=1000").with(headers: authorization)
        .to_return(mercury_json({ "accounts" => [account], "page" => { "nextPage" => nil, "previousPage" => nil } }))
      setup = Payroll::MercurySetup.new(company)
      setup.save!(actor: owner, attributes: { source_account_id: replacement_account_id, api_token: replacement_token })
      expect(setup.verify!(actor: owner)).to have_attributes(environment: "sandbox", source_account_id: replacement_account_id, read_verified?: true)
      request = stub_original_request
      transaction = stub_original_transactions

      expect(refresh).to have_attributes(payout_status: "reversed", source_account_id: account_id, settled_at:)
      expect(PayrollPtoRecovery.heads.where(payroll_run: run, employment:)).to be_empty
      expect(delivery.credit_review?(invoice)).to be(true)
      expect(PayrollConsultantInvoiceMailer).not_to receive(:invoice)
      PayrollConsultantInvoiceDeliveryJob.perform_now(attempt.id)
      expect(attempt.reload).to have_attributes(state: "failed", error_code: "source_review_required")
      expect(PayrollConsultantInvoice.sole.reload.attributes).to eq(issued)
      expect(delivery.pdf_bytes(invoice.reload, kind: :paid)).to eq(paid_pdf)
      expect(request).to have_been_requested.once
      expect(transaction).to have_been_requested.once
      expect(a_request(:post, %r{mercury\.com})).not_to have_been_made
    ensure
      file&.close
    end
  end

  it "confirms unchanged settlement only with the complete pinned transaction still sent" do
    stub_original_request
    stub_original_transactions([original_transaction.merge("status" => "sent")])

    expect { expect(refresh).to be_settled }.not_to change { @payout.reload.attributes }
    expect(settled_pto.kind).to eq("settled")
  end

  it "refuses a mismatched or unapproved original request before looking up transactions" do
    {
      "requestId" => replacement_account_id, "accountId" => replacement_account_id, "recipientId" => replacement_account_id,
      "paymentMethod" => "domesticWire", "amount" => 4_970.25, "status" => "pendingApproval"
    }.each do |field, value|
      stub_original_request(approved_request.merge(field => value))
      expect { refresh }.to raise_error(Payroll::Workflow::Conflict, /original ACH payout/), field
    end

    expect(a_request(:get, %r{/transactions})).not_to have_been_made
    expect(@payout.reload).to be_settled
    expect(settled_pto.kind).to eq("settled")
  end

  it "refuses missing, incomplete, conflicting or nonterminal historical transactions" do
    stub_original_request
    mismatches = { "id" => replacement_account_id, "accountId" => replacement_account_id, "requestId" => replacement_account_id,
                   "kind" => "wireFee", "amount" => -4_970.25, "status" => "pending" }
    alternatives = [[], [original_transaction, original_transaction]]
    mismatches.each { |field, value| alternatives << [original_transaction.merge(field => value)] }
    alternatives.each do |entries|
      stub_original_transactions(entries)
      expect { refresh }.to raise_error(Payroll::Workflow::Conflict, /original ACH payout/)
    end
    stub_original_transactions(total: 2)
    expect { refresh }.to raise_error(Payroll::Workflow::Conflict, /original ACH payout/)

    expect(@payout.reload).to be_settled
    expect(settled_pto.kind).to eq("settled")
  end

  it "requires the current token to have access to the original funding account" do
    stub_original_request
    stub_original_transactions([], status: 403)

    expect { refresh }.to raise_error(Payroll::Workflow::Conflict, /original ACH payout/)
    expect(@payout.reload).to be_settled
    expect(settled_pto.kind).to eq("settled")
  end

  it "keeps the verified reversal when a later response claims the transaction was sent" do
    stub_original_request
    stub_original_transactions
    refresh
    stub_original_transactions([original_transaction.merge("status" => "sent")])

    expect { refresh }.to raise_error(Payroll::Workflow::Conflict, /original ACH payout/)
    expect(@payout.reload).to have_attributes(payout_status: "reversed", transaction_status: "reversed", settled_at:)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("returned_review")
  end

  it "keeps strict refresh and unknown-payment reconciliation without a verified same-environment link" do
    expect { refresh(actor: worker) }.to raise_error(Payroll::Workflow::NotAuthorized)
    change_verified_source(environment: "live")
    expect { refresh }.to raise_error(Payroll::MercuryPayment::Blocked, /connection_changed/)
    change_verified_source(verified: false)
    expect { refresh }.to raise_error(Payroll::MercuryPayment::Blocked, /connection_missing/)
    change_verified_source
    @payout.update!(provider_transaction_id: nil)
    expect { refresh }.to raise_error(Payroll::MercuryPayment::Blocked, /connection_changed/)
    @payout.update!(provider_request_id: nil, payout_status: "unsent", transaction_status: nil, settled_at: nil,
      submitted_by: owner, submitted_at: 2.days.ago)
    expect { refresh }.to raise_error(Payroll::MercuryPayment::Blocked, /request_missing/)
    expect { service.reconcile!(actor: owner, payout_id: @payout.id, request_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked, /connection_changed/)
    expect(a_request(:any, %r{mercury\.com})).not_to have_been_made
  end
end
