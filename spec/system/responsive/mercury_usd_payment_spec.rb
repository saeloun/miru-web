# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury USD ACH submission", type: :system, js: true do
  include_context "approved mercury USD consultant payroll"

  it "shows the approved USD entitlement in the consultant invoice preview" do
    line = approve_usd_revision.payroll_payload.fetch("lines").sole
    expect(line.fetch("currency")).to eq("USD")
    expect(line.dig("amounts", "net_minor")).to eq(500_000)

    sign_in(accounts)
    path = "/payroll/#{run.id}/consultant-invoices"
    row = "section[aria-label='Consultant invoices'] article"
    visit path
    within find(row, text: worker.full_name, wait: 45) do
      net = find("dt", text: /Net .*entitlement/).find(:xpath, "..")
      expect(net).to have_text("Net USD entitlement USD 5,000.00", normalize_ws: true)
      expect(page).to have_text("Consultancy fee USD 5,000.00", normalize_ws: true)
    end

    allow_any_instance_of(Api::V1::PayrollConsultantInvoicesController).to receive(:approved_rows).and_wrap_original do |query, revision|
      query.call(revision).map { |row| row.except(:currency) }
    end
    visit path
    within find(row, text: worker.full_name, wait: 45) do
      net = find("dt", text: "Net entitlement", exact_text: true).find(:xpath, "..")
      expect(net).to have_text("Unavailable")
      expect(page).to have_no_text(/(?:USD|INR) 5,000\.00/)
    end
  end

  it "labels USD preparation correctly and saves the entered adjustments without conversion" do
    approve_usd_revision
    create(:expense, company:, user: worker, description: "Synthetic INR reimbursement", amount: "123.45", currency: "INR",
      date: Date.new(2026, 11, 10), status: :approved, approved_at: Time.utc(2026, 11, 12, 12))
    sign_in(accounts)
    visit "/payroll/#{run.id}"
    expect(page).to have_text("account ending 7890", wait: 45)
    expect(page).to have_no_button("Match recipient")

    row = find("[data-testid='preparation-consultant-#{employment.id}']", wait: 45)
    within(row) do
      expect(page).to have_text("Fee estimate USD 5,000.00")
      find("summary", text: "Service-period fee review").click
      expect(page).to have_field("Service-period base fee (USD)")
      expect(page).to have_text("Contractual monthly fee from 2026-11-01: USD 5,000.00")
      check "Include in this revision"
      find("label", text: "I reviewed:").find("input[type='checkbox']").check
      fill_in "Other earning (USD)", with: "100.25"
      fill_in "Other deduction (USD)", with: "25.75"
      fill_in "Withholding (USD)", with: "50.10"
      within(find("fieldset", text: "Reimbursements (never prorated)")) do
        expect(page).to have_text("Synthetic INR reimbursement")
        expect(page).to have_text("INR 123.45")
        expect(page).to have_text("INR reimbursements are paid separately from this USD payroll run.")
        expect(page).to have_no_css("input[type='checkbox']", visible: :all)
      end
    end

    button = find_button("Save revision for approval", disabled: false)
    page.scroll_to(button, align: :center)
    button.click
    expect(page).to have_text(/Current revision\s+2 ·/, wait: 45)

    line = run.reload.current_revision.payroll_payload.fetch("lines").sole
    expect(line.fetch("currency")).to eq("USD")
    expect(line.fetch("extras").sole).to include("code" => "other_earning", "amount_minor" => 10_025)
    expect(line.fetch("deductions").index_by { |entry| entry.fetch("code") }.transform_values { |entry| entry.fetch("amount_minor") })
      .to eq("other_deduction" => 2_575, "withholding" => 5_010)
    expect(line.fetch("amounts")).to include("net_minor" => 502_440)
    expect(line.fetch("reimbursements")).to be_empty
  end

  it "explains the required US bank details when an ACH recipient cannot be matched" do
    approve_usd_revision
    employment.employee_record.update!(private_details: us_bank.except("bank_routing_number", "bank_account_type"))

    sign_in(owner)
    visit "/payroll/#{run.id}"
    expect(page).to have_button("Match recipient", disabled: true, wait: 45)
    expect(page).to have_text(/9-digit routing number.*checking or savings/)
    expect(page).to have_no_text("IFSC and SWIFT")
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    expect(a_request(:get, %r{#{Regexp.escape(mercury_base)}/recipient/})).not_to have_been_made
  end

  it "shows the reconciliation hold and lets the owner refresh the original ACH receipt" do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    approve_usd_revision
    stub_ach_recipient
    service = Payroll::MercuryUsdPayment.new(run)
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 4_970.24)
    submitted = stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    request_url = "#{mercury_base}/request-send-money/#{request_id}"
    transaction_url = %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}
    stub_request(:get, request_url).to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "blocked", "amount" => -4_970.24)] }))
    allow(Payroll::PtoRecovery).to receive(:settle!).and_raise(Payroll::Workflow::Conflict, "Synthetic PTO failure")

    sign_in(owner)
    visit "/payroll/#{run.id}"
    expect(page).to have_css("[role='status']", text: "Mercury request: Pending approval", wait: 45)
    expect(page).to have_no_text("Bank transaction:")
    click_button "Refresh Mercury status"
    expect(page).to have_css("[role='status']", text: "Bank transaction: Blocked", wait: 45)
    expect(page).to have_text("Payout: Approved")
    expect(page).to have_text("Mercury request: Approved")

    stub_request(:get, request_url).to_return(mercury_json(request.merge("status" => "cancelled")))
    click_button "Refresh Mercury status"
    expect(page).to have_css("[role='status']", text: "Mercury request: Cancelled", wait: 45)
    expect(page).to have_text("Payout: Approved")
    expect(page).to have_text("Bank transaction: Blocked")
    expect(page).to have_no_button("Release unsent payout")
    expect(page).to have_no_button("Match recipient")

    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -4_970.24)] }))
    click_button "Refresh Mercury status"
    expect(page).to have_text("PTO reconciliation is pending.", wait: 45)
    expect(page).to have_text("Bank transaction: Sent")
    expect(page).to have_no_button("Send ACH for approval")
    expect(payout.reload.transaction_status).to eq("sent")
    expect(payout).not_to be_settled

    employment.employee_record.update!(private_details: us_bank.merge("bank_account_number" => "12345672001"))
    visit "/payroll/#{run.id}"
    expect(page).to have_text("account ending 7890", wait: 45)
    expect(page).to have_no_text("account ending 2001")

    allow(Payroll::PtoRecovery).to receive(:settle!).and_call_original
    click_button "Refresh Mercury status"
    expect(page).to have_no_text("PTO reconciliation is pending.", wait: 45)
    expect(payout.reload).to be_settled
    expect(submitted).to have_been_requested.once
  end

  it "lets the owner release an untouched ACH payout before matching a different recipient" do
    approve_usd_revision
    stub_ach_recipient
    sign_in(owner)
    visit "/payroll/#{run.id}"
    expect(page).to have_field("Mercury recipient ID", wait: 45)
    fill_in "Mercury recipient ID", with: recipient_id
    click_button "Match recipient"
    button = find_button("Release unsent payout", wait: 45)
    payout = PayrollMercuryUsdPayout.open.sole

    WebMock.reset_executed_requests!
    button.click

    expect(page).to have_field("Mercury recipient ID", with: "", wait: 45)
    expect(page).to have_no_button("Release unsent payout")
    expect(payout.reload.released_at).to be_present
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made

    replacement_id = SecureRandom.uuid
    stub_request(:get, "#{mercury_base}/recipient/#{replacement_id}")
      .to_return(mercury_json(ach_recipient.merge("id" => replacement_id)))
    fill_in "Mercury recipient ID", with: replacement_id
    click_button "Match recipient"
    expect(page).to have_button("Release unsent payout", wait: 45)
    expect(PayrollMercuryUsdPayout.open.sole.mercury_recipient_id).to eq(replacement_id)
  end

  it "holds an uncertain submission and lets the owner find the original Mercury request" do
    approve_usd_revision
    stub_ach_recipient
    payout = Payroll::MercuryUsdPayment.new(run).link!(actor: owner, employment_id: employment.id, recipient_id:)
    response = mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000))
    endpoint = "#{mercury_base}/account/#{account_id}/request-send-money"
    request = stub_request(:post, endpoint).to_return(lambda do |_posted|
      overlap = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Payroll::MercuryUsdPayment.new(PayrollRun.find(run.id)).submit!(actor: User.find(owner.id), payout_id: payout.id)
        rescue Payroll::MercuryPayment::Blocked => error
          error.codes
        end
      end
      expect(overlap.value).to eq(["submission_uncertain"])
      raise Net::ReadTimeout
    end, response)

    sign_in(owner)
    visit "/payroll/#{run.id}"
    click_button "Send ACH for approval"

    expect(page).to have_text("Outcome unknown. Reconcile before anything else")
    expect(page).to have_text("Confirm the request in Mercury before starting another payout.")
    expect(page).to have_no_button("Send ACH for approval")
    expect(page).to have_no_button("Release unsent payout")
    expect(page).to have_no_button("Refresh Mercury status")
    expect(payout.reload).to be_submission_unconfirmed

    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(
      mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)))
    fill_in "Mercury approval request ID", with: request_id
    click_button "Link original Mercury request"

    expect(page).to have_button("Refresh Mercury status")
    expect(page).to have_no_button("Send ACH for approval")
    expect(page).to have_no_button("Link original Mercury request")
    expect(payout.reload).to have_attributes(provider_request_id: request_id, payout_status: "pending_approval")
    expect(request).to have_been_requested.once
  end

  it "retries an unavailable ACH review without replaying an uncertain submission" do
    approve_usd_revision
    stub_ach_recipient
    payout = Payroll::MercuryUsdPayment.new(run).link!(actor: owner, employment_id: employment.id, recipient_id:)
    review_available = true
    allow_any_instance_of(Api::V1::PayrollMercuryUsdPaymentsController).to receive(:index).and_wrap_original do |index|
      if review_available
        index.call
      else
        index.receiver.render json: { errors: "Synthetic ACH review outage" }, status: :service_unavailable
      end
    end
    request = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do
      review_available = false
      raise Net::ReadTimeout
    end

    sign_in(owner)
    visit "/payroll/#{run.id}"
    find_button("Send ACH for approval", wait: 45).click
    expect(page).to have_text("The ACH submission is on hold.")
    expect(page).to have_button("Retry loading ACH payouts", wait: 45)
    expect(page).to have_text("account ending 7890")
    expect(page).to have_button("Send ACH for approval", disabled: true)

    review_available = true
    click_button "Retry loading ACH payouts"
    expect(page).to have_text("Outcome unknown. Reconcile before anything else")
    expect(page).to have_field("Mercury approval request ID")
    expect(page).to have_no_button("Send ACH for approval")

    review_available = false
    visit "/payroll/#{run.id}"
    expect(page).to have_button("Retry loading ACH payouts", wait: 45)
    expect(page).to have_no_field("Mercury approval request ID")
    review_available = true
    click_button "Retry loading ACH payouts"
    expect(page).to have_field("Mercury approval request ID")
    expect(page).to have_no_button("Retry loading ACH payouts")
    expect(payout.reload).to be_submission_unconfirmed
    expect(request).to have_been_requested.once
  end

  it "searches a held ACH approval without replaying the submission" do
    approve_usd_revision
    stub_ach_recipient
    payout = Payroll::MercuryUsdPayment.new(run).link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    path = "#{mercury_base}/request-send-money"
    query = { "accountId" => account_id, "limit" => PayrollProviders::MercuryClient::REQUESTS_PAGE_LIMIT.to_s }
    sign_in(owner)
    visit "/payroll/#{run.id}"

    stub_request(:get, path).with(query:).to_return(mercury_json({ "requests" => [], "page" => { "nextPage" => nil } }))
    find_button("Find matching Mercury request", wait: 45).click
    expect(page).to have_text("Mercury did not return one matching approval request. This payout stays on hold.", wait: 45)
    expect(payout.reload).to be_submission_unconfirmed

    stub_request(:get, path).with(query:).to_return(mercury_json({ "requests" => [request], "page" => { "nextPage" => nil } }))
    stub_request(:get, "#{path}/#{request_id}").to_return(mercury_json(request))
    click_button "Find matching Mercury request"
    expect(page).to have_button("Refresh Mercury status", wait: 45)
    expect(page).to have_no_button("Send ACH for approval")
    expect(payout.reload).to have_attributes(provider_request_id: request_id, payout_status: "pending_approval", released_at: nil)
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end
end
