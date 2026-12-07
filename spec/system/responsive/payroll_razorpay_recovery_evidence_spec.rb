# frozen_string_literal: true

require "rails_helper"
require "tempfile"
require "tmpdir"

RSpec.describe "Razorpay payroll recovery evidence", type: :system, js: true do
  include_context "approved mercury consultant payroll"

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  let(:compensation) do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: run.period, monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: legal_name,
      change_reason: "Synthetic India funding")
  end
  let(:fixture) { Rails.root.join("spec/support/fixtures/pdf-file.pdf") }
  let(:reference) { "Synthetic private payout receipt" }
  let(:revision) do
    prepared = Payroll::ConsultantRevision.new(run, actor: accounts).create!(
      consultants: [{ employment_id: employment.id, acknowledged: true }], cutoff: Date.current.iso8601,
      expected_digest: nil, idempotency_key: "browser-recovery-revision")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: prepared.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: prepared.digest)
    prepared
  end
  let(:payout) do
    PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
      consultant_compensation: compensation, prepared_by: owner, submitted_by: owner,
      amount_minor: revision.payroll_payload.dig("lines", 0, "amounts", "net_minor"), payout_status: "failed",
      validation_status: "active", bank_details_digest: synthetic_india_bank_digest, account_mask: "9012",
      idempotency_key: SecureRandom.uuid, source_context_digest: "a" * 64, validated_fund_account_id: "fa_synthetic",
      razorpay_payout_id: "pout_synthetic", submitted_at: 1.hour.ago)
  end

  before do
    compensation
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours: "1")
  end

  it "lets an Owner match an existing payout without sending another payment" do
    debit_account = "123456789012"
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: debit_account })
    PayrollRazorpayPayout.where(id: payout.id).update_all(payout_status: "unsent", razorpay_payout_id: nil,
      source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    provider_payout_id = "pout_known"
    readback = stub_request(:get, "https://api.razorpay.com/v1/payouts/#{provider_payout_id}").to_return(status: 200,
      body: { id: provider_payout_id, entity: "payout", status: "processing", amount: payout.amount_minor, currency: "INR",
              mode: "NEFT", purpose: "salary", reference_id: payout.provider_reference, fund_account_id: payout.validated_fund_account_id,
              debit_account_number: debit_account, notes: { internal: "Synthetic private provider metadata" } }.to_json,
      headers: { "Content-Type" => "application/json" })
    console_errors = []
    browser = page.driver.browser.page
    browser.on("Runtime.exceptionThrown") { |event| console_errors << event.dig("exceptionDetails", "text") }
    browser.on("Runtime.consoleAPICalled") { |event| console_errors << event if event["type"] == "error" }

    with_forgery_protection do
      sign_in accounts
      visit "/payroll/#{run.id}"
      within(find("[aria-label='RazorpayX salary']", wait: 45)) do
        expect(page).to have_text("Awaiting payout confirmation", wait: 30)
        expect(page).to have_no_field("Existing RazorpayX payout ID")
      end

      sign_in owner
      page.current_window.resize_to(390, 844)
      visit "/payroll/#{run.id}"
      expect(page).to have_css("h2", text: "Accounts preparation", exact_text: true, wait: 45)
      within(find("[aria-label='RazorpayX salary']", wait: 45)) do
        expect(page).to have_text("Awaiting payout confirmation", wait: 30)
        expect(page).to have_button("Pay with RazorpayX", disabled: true)
        expect(page).to have_text("Matching an existing payout sends no payment.")
        fill_in "Existing RazorpayX payout ID", with: provider_payout_id
        click_button "Match existing payout"
        expect(page).to have_text("active · processing", wait: 30)
        expect(page).to have_no_field("Existing RazorpayX payout ID")
        expect(page).to have_no_text("Synthetic private provider metadata")
        expect(page).to have_no_text(debit_account)
      end
    end

    expect(readback).to have_been_requested.once
    expect(a_request(:post, "https://api.razorpay.com/v1/payouts")).not_to have_been_made
    expect(PayrollRazorpayPayout.where(payroll_run: run).sole).to eq(payout)
    expect(payout.reload).to have_attributes(payout_status: "processing", razorpay_payout_id: provider_payout_id, released_at: nil)
    expect(console_errors).to be_empty
  end

  it "lets assigned Accounts keep and retrieve private evidence while preserving the held payout" do
    payout_before = payout.attributes
    pto_before = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes
    errors = []
    browser = page.driver.browser.page
    browser.on("Runtime.exceptionThrown") { |event| errors << event.dig("exceptionDetails", "text") }
    browser.on("Runtime.consoleAPICalled") do |event|
      errors << event["args"].map { |arg| arg["value"] || arg["description"] }.join(" ") if event["type"] == "error"
    end

    with_forgery_protection do
      sign_in owner
      page.current_window.resize_to(1400, 1000)
      visit "/payroll/#{run.id}"
      within(find("[aria-label='RazorpayX salary']", wait: 45)) do
        expect(page).to have_text("active · failed", wait: 45)
        expect(page).not_to have_button("Recovery evidence")
      end

      sign_in accounts
      page.current_window.resize_to(390, 844)
      visit "/payroll/#{run.id}"
      open_recovery_evidence
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_text("No recovery evidence recorded.")
        select "Provider receipt", from: "Evidence type"
        fill_in "Evidence reference", with: reference
        attach_file "Evidence file", fixture
        click_button "Save recovery evidence"
        expect(page).to have_css("[role='status']", text: "Recovery evidence saved.")
        expect(page).not_to have_text(reference)
        expect(page).to have_field("Evidence reference", with: "")
        expect(page.evaluate_script("window.innerWidth")).to eq(390)
        expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      end
      capture("razorpay-recovery-evidence-mobile")

      document = PayrollRazorpayRecoveryDocument.sole
      page.current_window.resize_to(1400, 1000)
      visit "/payroll/#{run.id}"
      open_recovery_evidence
      within("[aria-label='Payout recovery evidence']") do
        link = find_link("Download provider receipt ##{document.id}")
        path = "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{payout.id}/recovery_documents/#{document.id}"
        expect(URI.parse(link[:href])).to eq(URI.join(page.current_url, "#{path}?company_id=#{company.id}"))
        expect(page).not_to have_text(reference)
        Dir.mktmpdir("razorpay-recovery-evidence") do |directory|
          downloads = page.driver.browser.downloads
          downloads.set_behavior(save_path: directory)
          expect(downloads.wait(10) { link.click }).to be(true)
          expect(File.binread(File.join(directory, "recovery-evidence.pdf"))).to eq(File.binread(fixture))
        end
      end
      capture("razorpay-recovery-evidence-desktop")
    end
    expect(payout.reload.attributes).to eq(payout_before)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes).to eq(pto_before)
    expect(PayrollConsultantInvoice.where(payroll_run: run)).to be_empty
    expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
    expect(errors).to be_empty
  end

  it "records returned INR principal against a retained statement and keeps a reversed payout on hold" do
    upload = Rack::Test::UploadedFile.new(fixture, "application/pdf")
    prior_statement = Payroll::RazorpayRecoveryEvidence.new(run).record!(actor: accounts, payout_id: payout.id,
      expected_digest: revision.digest, kind: "bank_statement", reference: "Synthetic prior statement",
      idempotency_key: "browser-prior-statement",
      file: ActionDispatch::Http::UploadedFile.new(tempfile: upload.tempfile, filename: "synthetic.pdf", type: "application/pdf"))
    payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago)
    payout_before = payout.attributes
    pto_before = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes
    returned_on = company.resolved_time_zone.today
    remaining = payout.amount_minor - 7_525
    first_reference = "Synthetic bank return line"

    with_forgery_protection do
      sign_in accounts
      page.current_window.resize_to(390, 844)
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_css("dl", text: /Recorded return principal\s+₹0\.00/)
        expect(page).to have_link("Download bank statement ##{prior_statement.id}")
        expect(page).to have_no_button("Record bank return")
        select "Provider receipt", from: "Evidence type"
        fill_in "Evidence reference", with: reference
        attach_file "Evidence file", fixture
        click_button "Save recovery evidence"
        expect(page).to have_css("[role='status']", text: "Recovery evidence saved.")
        expect(page).to have_no_button("Record bank return")

        select "Bank statement", from: "Evidence type"
        fill_in "Evidence reference", with: "Synthetic retained statement"
        attach_file "Evidence file", fixture
        click_button "Save recovery evidence"
        expect(page).to have_button("Record bank return")
        statement = PayrollRazorpayRecoveryDocument.where(kind: "bank_statement").where.not(id: prior_statement.id).sole

        within("form[aria-label='Record bank return']") do
          expect(page).to have_select("Bank statement for this reversal",
            options: ["Select a retained bank statement", "Bank statement ##{statement.id}"])
          select "Bank statement ##{statement.id}", from: "Bank statement for this reversal"
          fill_in "Returned principal (INR)", with: "75.25"
          fill_in "Bank return date", with: returned_on.iso8601
          fill_in "Bank return reference", with: first_reference
          click_button "Record bank return"
        end
        expect(page).to have_css("[role='status']", text: "Bank return recorded.")
        expect(page).to have_css("dl", text: /Recorded return principal\s+₹75\.25/)
        remaining_total = find("dt", exact_text: "Remaining principal to reconcile").sibling("dd")
        expect(remaining_total).to have_text(format("₹%.2f", remaining / 100.0), exact: true)
        expect(page).to have_no_button("Confirm full return")
        expect(page).not_to have_text(first_reference)
        expect(PayrollRazorpayBankReturn.sole).to have_attributes(actor_id: accounts.id, returned_on:, amount_minor: 7_525,
          payroll_razorpay_recovery_document_id: statement.id)

        within("form[aria-label='Record bank return']") do
          select "Bank statement ##{statement.id}", from: "Bank statement for this reversal"
          fill_in "Returned principal (INR)", with: format("%.2f", remaining / 100.0)
          fill_in "Bank return date", with: returned_on.iso8601
          fill_in "Bank return reference", with: "Synthetic final bank return line"
          click_button "Record bank return"
        end
        expect(page).to have_css("dl", text: /Remaining principal to reconcile\s+₹0\.00/)
        expect(page).to have_no_button("Record bank return")
        expect(page).to have_text("Recording a bank return keeps the payout on hold.")
        expect(page).to have_link("Download bank statement ##{statement.id}")
        fill_in "How did you verify the full return?", with: "Checked both entries in the original bank statement"
        click_button "Confirm full return"
        expect(page).to have_css("[role='status']", text: "Full bank return confirmed. The payout remains on hold.")
        expect(page).to have_no_button("Confirm full return")
        expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      end
      capture("razorpay-bank-return-mobile")
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      expect(page).to have_css("[role='status']", text: "Full bank return confirmed. The payout remains on hold.")
    end

    expect(PayrollRazorpayBankReturn.sum(:amount_minor)).to eq(payout.amount_minor)
    expect(PayrollRazorpayReturnReview.sole).to have_attributes(actor_id: accounts.id, amount_minor: payout.amount_minor)
    expect(payout.reload.attributes).to eq(payout_before)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes).to eq(pto_before)
    expect(PayrollConsultantInvoice.where(payroll_run: run)).to be_empty
    expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
  end

  it "lets the assigned Owner prepare one approved replacement while keeping the payout held" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    payout.update!(payout_status: "reversed", settled_at: 30.minutes.ago)
    held = payout.reload.attributes
    statement = verify_replacement_return
    successor = workflow.revise!(actor: accounts, payload: revision.payroll_payload,
      expected_digest: revision.digest, idempotency_key: "replacement-browser")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: successor.digest)

    with_forgery_protection do
      sign_in owner
      page.current_window.resize_to(390, 844)
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_text("A newer payroll revision needs Accounts and Owner approval.")
        expect(page).to have_no_button("Record replacement approval")
        expect(page).to have_no_button("Prepare replacement payout")
        expect(page).to have_no_link("Download bank statement ##{statement.id}")
      end

      workflow.approve!(actor: owner, stage: "final", expected_digest: successor.digest)
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      message = "Replacement approval recorded for payroll revision #{successor.number}. The payout remains on hold."
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_text("This action sends no payment. The payout stays on hold.")
        click_button "Record replacement approval"
        expect(page).to have_css("[role='status']", text: message)
        expect(page).to have_no_button("Record replacement approval")
        expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      end
      capture("razorpay-replacement-approval-mobile")
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      expect(page).to have_css("[role='status']", text: message)
      within("[aria-label='Payout recovery evidence']") do
        click_button "Prepare replacement payout"
        expect(page).to have_css("[role='status']", text: "Replacement prepared. The original payout remains on hold.")
        expect(page).to have_no_button("Prepare replacement payout")
      end
      capture("razorpay-replacement-prepared-mobile")
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      expect(page).to have_css("[role='status']", text: "Replacement prepared. The original payout remains on hold.")

      sign_in accounts
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_link("Download bank statement ##{statement.id}")
        expect(page).to have_no_button("Record replacement approval")
        expect(page).to have_no_button("Prepare replacement payout")
      end
    end

    approval = PayrollRazorpayReplacementApproval.sole
    expect(approval.payroll_revision).to eq(successor)
    expect(PayrollRazorpayReplacementPreparation.find_by!(replacement_approval: approval)).to have_attributes(original_payout: payout)
    expect(PayrollRazorpayPayout.where(payroll_run: run, released_at: nil).sole.attributes).to eq(held)
    expect(PayrollIndiaHandoff.where(payroll_run: run)).to be_empty
    expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
  end

  it "lets the Owner resume the same unsent test replacement after a new approval" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    payout.reload.update!(payout_status: "reversed", settled_at: 30.minutes.ago, name_match: "matched")
    held = payout.attributes
    verify_replacement_return
    evidence = Payroll::RazorpayRecoveryEvidence.new(run)
    previous = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
    approval = evidence.bind_replacement_revision!(actor: owner, payout_id: payout.id, expected_digest: previous.digest)
    prepared = evidence.prepare_replacement!(actor: owner, payout_id: payout.id, approval_id: approval.id, expected_digest: previous.digest)
    allow(ENV).to receive(:[]).with(Payroll::RazorpayWrites::SWITCH).and_return("test")

    claim = nil
    successor = nil
    PayrollRazorpayReplacementDispatch.transaction do
      claim = Payroll::RazorpayReplacementDispatch.new(run).submit!(actor: owner, payout_id: payout.id,
        preparation_reference: prepared.reference, expected_digest: previous.digest)
      successor = workflow.revise!(actor: accounts, payload: previous.payroll_payload, expected_digest: previous.digest,
        idempotency_key: "browser-resume-test-replacement")
    end
    expect(claim.reload).to be_wire_admission_pending
    expect(a_request(:post, %r{razorpay\.com})).not_to have_been_made

    payload = { id: "pout_replacement", entity: "payout", status: "processing", currency: "INR", mode: "NEFT", purpose: "salary",
                amount: payout.amount_minor, fund_account_id: payout.validated_fund_account_id, reference_id: "rep-#{prepared.reference}" }
    headers = { "Content-Type" => "application/json" }
    sent = stub_request(:post, "https://api.razorpay.com/v1/payouts")
      .with(headers: { "X-Payout-Idempotency" => prepared.reference }).to_return(body: payload.to_json, headers:)
    readback = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_replacement")
      .with(basic_auth: [provider.key_id, provider.key_secret])
      .to_return(body: payload.merge(status: "processed", debit_account_number: provider.payout_account_number).to_json, headers:)

    with_forgery_protection do
      sign_in owner
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      within("[aria-label='Payout recovery evidence']") do
        expect(page).to have_text("A newer payroll revision needs Accounts and Owner approval.")
        expect(page).to have_no_button("Resume test replacement")
      end

      workflow.approve!(actor: accounts, stage: "accounts", expected_digest: successor.digest)
      workflow.approve!(actor: owner, stage: "final", expected_digest: successor.digest)
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      within("[aria-label='Payout recovery evidence']") do
        click_button "Record replacement approval"
        expect(page).to have_button("Resume test replacement")
        expect(page).to have_no_button("Prepare replacement payout")
        click_button "Resume test replacement"
        expect(page).to have_button("Read test replacement status")
        expect(page).to have_no_button("Resume test replacement")
        click_button "Read test replacement status"
        expect(page).to have_text("Test replacement status: processed")
      end
    end

    expect(PayrollRazorpayReplacementPreparation.sole).to eq(prepared)
    expect(PayrollRazorpayReplacementDispatch.sole).to eq(claim)
    expect(claim.reload.status).to eq("processed")
    expect(payout.reload.attributes).to eq(held)
    expect(sent).to have_been_requested.once
    expect(readback).to have_been_requested.once
  end

  it "lets assigned Accounts record verified test replacement credit and keeps payroll on hold" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    PayrollRazorpayPayout.where(id: payout.id).update_all(source_context_digest: PayrollRazorpayPayout.source_digest(provider))
    payout.reload.update!(payout_status: "reversed", settled_at: 30.minutes.ago, name_match: "matched")
    amount = format("%.2f", payout.amount_minor.to_d / 100)
    date = Date.current.iso8601
    original_credit = payout.create_bank_credit!(**Payroll::IndiaCredit.attributes(run, amount:, credited_on: date,
      reference: "Synthetic original credit"), company:, actor: accounts)
    payout.update_columns(credit_settled_at: Time.current)
    verify_replacement_return

    recovery = Payroll::RazorpayRecoveryEvidence.new(run)
    successor = approve_revision(payload: revision.payroll_payload, parent: revision.digest)
    approval = recovery.bind_replacement_revision!(actor: owner, payout_id: payout.id, expected_digest: successor.digest)
    preparation = recovery.prepare_replacement!(actor: owner, payout_id: payout.id, approval_id: approval.id,
      expected_digest: successor.digest)
    dispatch = PayrollRazorpayReplacementDispatch.create!(preparation:, claimed_by: owner, amount_minor: payout.amount_minor,
      source_context_digest: payout.source_context_digest, fund_account_id: payout.validated_fund_account_id,
      payload_digest: "a" * 64, wire_admission_enabled: true, claimed_at: Time.current)
    admission = PayrollRazorpayWireAdmission.create!(dispatch:, approval:, admitted_at: Time.current)
    dispatch.observe_provider_status!("pout_replacement", "processed")
    detail = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_replacement")
      .with(basic_auth: [provider.key_id, provider.key_secret])
      .to_return(headers: { "Content-Type" => "application/json" }, body: {
        id: "pout_replacement", entity: "payout", status: "processed", mode: "NEFT", purpose: "salary",
        amount: payout.amount_minor, currency: "INR", fund_account_id: payout.validated_fund_account_id,
        reference_id: "rep-#{preparation.reference}", debit_account_number: provider.payout_account_number
      }.to_json)
    original_state = payout.reload.attributes
    pto_state = PayrollPtoRecovery.where(payroll_run: run).order(:id).map(&:attributes)
    credit_reference = "Synthetic beneficiary replacement credit"
    receipt = fixture.binread + "\n% Synthetic beneficiary replacement credit\n"
    errors = []
    page.driver.browser.page.on("Runtime.exceptionThrown") { |event| errors << event.dig("exceptionDetails", "text") }

    Tempfile.create(["replacement-credit", ".pdf"]) do |file|
      file.binmode
      file.write(receipt)
      file.flush
      with_forgery_protection do
        sign_in_through_ui accounts
        expect(page).to have_current_path("/payments", ignore_query: true, wait: 45)
        page.current_window.resize_to(390, 844)
        visit "/payroll/#{run.id}"
        open_recovery_evidence("reversed")
        within("[aria-label='Payout recovery evidence']") do
          within("form[aria-label='Record test replacement credit']") do
            fill_in "Credited amount (INR)", with: "1.00"
            fill_in "Beneficiary credit date", with: date
            fill_in "Beneficiary credit reference", with: credit_reference
            attach_file "Beneficiary credit receipt", file.path
            click_button "Record test replacement credit"
          end
          message = "Beneficiary credit must match the full approved INR amount"
          expect(page).to have_css("[role='alert']", exact_text: message)
          expect(page).to have_css("[role='alert']:focus", exact_text: message)
          within("form[aria-label='Record test replacement credit']") do
            expect(page).to have_button("Record test replacement credit", disabled: false)
            expect(page).to have_field("Credited amount (INR)", with: "1.00")
            expect(page).to have_field("Beneficiary credit date", with: date)
            expect(page).to have_field("Beneficiary credit reference", with: credit_reference)
            fill_in "Credited amount (INR)", with: amount
            click_button "Record test replacement credit"
          end
          expect(page).to have_css("[role='status']:focus", text: "Test replacement credit recorded. The original payout remains on hold.")
          expect(page).to have_no_text(credit_reference)
          expect(page).to have_no_button("Record test replacement credit")
          expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
        end
        capture("razorpay-replacement-credit-mobile")

        visit "/payroll/#{run.id}"
        open_recovery_evidence("reversed")
        within("[aria-label='Payout recovery evidence']") do
          expect(page).to have_css("[role='status']", text: "Test replacement credit recorded. The original payout remains on hold.", wait: 45)
          expect(page).to have_no_button("Record test replacement credit")
        end
      end
    end

    evidence = PayrollRazorpayReplacementCreditEvidence.sole
    expect(evidence).to have_attributes(dispatch:, wire_admission: admission, original_credit:, actor: accounts)
    expect(evidence.receipt_blob.download).to eq(receipt)
    expect(payout.reload.attributes).to eq(original_state)
    expect(PayrollRazorpayPayout.where(payroll_run: run).sole).to eq(payout)
    expect(PayrollPtoRecovery.where(payroll_run: run).order(:id).map(&:attributes)).to eq(pto_state)
    expect(PayrollIndiaCredit.sole).to eq(original_credit)
    expect(detail).to have_been_requested.once
    expect(a_request(:post, /razorpay\.com/)).not_to have_been_made
    expect(errors).to be_empty
  end

  def verify_replacement_return
    service = Payroll::RazorpayRecoveryEvidence.new(run)
    upload = Rack::Test::UploadedFile.new(fixture, "application/pdf")
    statement = service.record!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, kind: "bank_statement",
      reference:, idempotency_key: "browser-replacement-statement",
      file: ActionDispatch::Http::UploadedFile.new(tempfile: upload.tempfile, filename: "synthetic.pdf", type: "application/pdf"))
    service.record_bank_return!(actor: accounts, payout_id: payout.id, document_id: statement.id, expected_digest: revision.digest,
      amount: format("%.2f", payout.amount_minor.to_d / 100), returned_on: Date.current.iso8601, reference: "Synthetic replacement return")
    service.confirm_full_return!(actor: accounts, payout_id: payout.id, expected_digest: revision.digest, reason: "Synthetic return verified")
    statement
  end

  def open_recovery_evidence(status = "failed")
    within(find("[aria-label='RazorpayX salary']", wait: 45)) do
      expect(page).to have_text("active · #{status}", wait: 45)
      click_button "Recovery evidence"
    end
  end

  def capture(name)
    return unless ENV["RAZORPAY_RECOVERY_SCREENSHOTS"]

    page.scroll_to(find("[aria-label='Payout recovery evidence']"), align: :center)
    area = page.evaluate_script("({x: window.scrollX, y: window.scrollY, width: window.innerWidth, height: window.innerHeight})")
    page.save_screenshot(Rails.root.join("tmp", "#{name}.png"), area:)
  end
end
