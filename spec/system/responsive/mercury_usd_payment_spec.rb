# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury USD ACH submission", type: :system, js: true do
  include_context "approved mercury USD consultant payroll"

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
