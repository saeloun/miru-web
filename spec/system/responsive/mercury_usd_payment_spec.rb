# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury USD ACH submission", type: :system, js: true do
  include_context "approved mercury USD consultant payroll"

  it "labels USD preparation correctly and saves the entered adjustments without conversion" do
    approve_usd_revision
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
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -4_970.24)] }))
    allow(Payroll::PtoRecovery).to receive(:settle!).and_raise(Payroll::Workflow::Conflict, "Synthetic PTO failure")

    sign_in(owner)
    visit "/payroll/#{run.id}"
    find_button("Refresh Mercury status", wait: 45).click
    expect(page).to have_text("PTO reconciliation is pending.", wait: 45)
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
end
