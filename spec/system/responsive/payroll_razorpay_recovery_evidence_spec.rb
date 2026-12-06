# frozen_string_literal: true

require "rails_helper"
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
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_text("active · failed")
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
        expect(page).to have_css("[role='status']", text: "Full bank return confirmed. A replacement still requires a new payroll approval.")
        expect(page).to have_no_button("Confirm full return")
        expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      end
      capture("razorpay-bank-return-mobile")
      visit "/payroll/#{run.id}"
      open_recovery_evidence("reversed")
      expect(page).to have_css("[role='status']", text: "Full bank return confirmed. A replacement still requires a new payroll approval.")
    end

    expect(PayrollRazorpayBankReturn.sum(:amount_minor)).to eq(payout.amount_minor)
    expect(PayrollRazorpayReturnReview.sole).to have_attributes(actor_id: accounts.id, amount_minor: payout.amount_minor)
    expect(payout.reload.attributes).to eq(payout_before)
    expect(PayrollRazorpayPayout.bank_activity).to include(payout)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).attributes).to eq(pto_before)
    expect(PayrollConsultantInvoice.where(payroll_run: run)).to be_empty
    expect(a_request(:any, /razorpay\.com|mercury\.com/)).not_to have_been_made
  end

  def open_recovery_evidence(status = "failed")
    within("[aria-label='RazorpayX salary']") do
      expect(page).to have_text("active · #{status}")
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
