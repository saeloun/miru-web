# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::ContractorPayments do
  let(:company) { create(:company) }
  let(:owner) { create(:user, current_workspace: company) }
  let(:consultant_user) { create(:user, current_workspace: company, email: "contractor@example.com") }
  let(:employment) { create(:employment, company:, user: consultant_user, resigned_at: nil) }
  let(:service) { described_class.new(company) }
  let(:provider) do
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER).tap do |record|
      record.update!(payroll_api_id: "2631", payroll_api_key: "synthetic-payroll-key")
    end
  end

  before do
    stub_request(:get, %r{\Ahttps://api\.pwnedpasswords\.com/}).to_return(status: 200, body: "")
    enable_synthetic_payroll(company.id)
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: "Synthetic Entity",
      change_reason: "Synthetic India terms")
    provider
  end

  around { |example| VCR.turned_off { example.run } }

  def create_payment
    service.create!(actor: owner, employment_id: employment.id, amount: "2000", tax: "360",
      purpose: "professional-services", execute_on: "2026-12-15", remarks: "December fee")
  end

  it "creates a pending contractor payment and stores the provider payment id" do
    request = stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").with { |posted|
      body = JSON.parse(posted.body)
      body.dig("request", "sub-type") == "create" && body.dig("data", "from") == owner.email &&
        body.dig("data", "to") == "contractor@example.com" && body.dig("data", "amount") == 2000 &&
        body.dig("data", "tax") == 360 && body.dig("data", "purpose") == "professional-services" &&
        body.dig("data", "executeOn") == "2026-12-15" && body.dig("data", "remarks").start_with?("December fee\nmiru-")
    }.to_return(status: 200, body: { status: "ok", "payment-id": 13908 }.to_json, headers: { "Content-Type" => "application/json" })

    payment = create_payment

    expect(payment.status).to eq("pending")
    expect(payment.provider_payment_id).to eq(13908)
    expect(payment.amount_minor).to eq(200_000)
    expect(payment.tax_minor).to eq(36_000)
    expect(request).to have_been_requested.once
  end

  it "does not call RazorpayX Payroll when writes are not live" do
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
    request = stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment")

    expect { create_payment }.to raise_error(described_class::Blocked, "razorpay_payroll_writes_disabled")
    expect(request).not_to have_been_requested
    expect(PayrollContractorPayment.count).to eq(0)
  end

  it "keeps an unconfirmed create unknown and refuses a second payment" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_timeout

    expect { create_payment }.to raise_error(described_class::OutcomeUnknown)
    expect(PayrollContractorPayment.sole.status).to eq("unknown")
    expect { create_payment }.to raise_error(described_class::Blocked, "submission_outcome_unknown")
    expect(PayrollContractorPayment.count).to eq(1)
  end

  it "adopts an unknown payment when the pending list contains its reference" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_timeout
    expect { create_payment }.to raise_error(described_class::OutcomeUnknown)
    token = PayrollContractorPayment.sole.reference_token
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return do |posted|
      subtype = JSON.parse(posted.body).dig("request", "sub-type")
      body = if subtype == "get-status"
        { amount: "2000.00", tax: "360.00", paid: false }
      else
        { payments: [{ "id" => 13909, "to" => "contractor@example.com", "amount" => "2000.00", "tax" => "360.00",
          "purpose" => "professional-services", "remarks" => "December fee\n#{token}" }], count: 1 }
      end
      { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end

    service.sync!(actor: owner)

    expect(PayrollContractorPayment.sole).to have_attributes(status: "pending", provider_payment_id: 13909)
  end

  it "deletes a pending payment and records a later paid status" do
    paid = false
    payment_id = 13908
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return do |posted|
      subtype = JSON.parse(posted.body).dig("request", "sub-type")
      body = case subtype
             when "create" then { status: "ok", "payment-id": payment_id }
             when "get-status" then { amount: "2000.00", tax: "360.00", paid: }
             else { status: "ok" }
      end
      { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end

    payment = create_payment
    service.delete!(actor: owner, id: payment.id)
    expect(payment.reload.status).to eq("deleted")

    payment_id = 13910
    replacement = create_payment
    paid = true
    expect { service.delete!(actor: owner, id: replacement.id) }.to raise_error(described_class::Blocked, "already_paid")
    expect(replacement.reload.status).to eq("paid")
  end

  it "rejects a person who is not a consultant" do
    staff = create(:employment, company:, resigned_at: nil)

    expect {
      service.create!(actor: owner, employment_id: staff.id, amount: "10", tax: "0", purpose: "reimb-no-tds",
        execute_on: "2026-12-15", remarks: "")
    }.to raise_error(described_class::Blocked, "consultant_required")
  end

  it "continues syncing remaining payments when one payment returns a mismatched amount" do
    first = PayrollContractorPayment.create!(
      company:, employment:, created_by: owner, provider_payment_id: 20001, amount_minor: 200_000, tax_minor: 0,
      purpose: "professional-services", execute_on: Date.new(2026, 12, 15), reference_token: "miru-sync-1", status: "pending"
    )
    second = PayrollContractorPayment.create!(
      company:, employment:, created_by: owner, provider_payment_id: 20002, amount_minor: 200_000, tax_minor: 0,
      purpose: "professional-services", execute_on: Date.new(2026, 12, 16), reference_token: "miru-sync-2", status: "pending"
    )
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return do |posted|
      parsed = JSON.parse(posted.body)
      body = case parsed.dig("request", "sub-type")
             when "list-pending" then { payments: [], count: 0 }
             when "get-status"
               if parsed.dig("data", "id") == 20001
                 { amount: "9999.00", tax: "0.00", paid: true }
               else
                 { amount: "2000.00", tax: "0.00", paid: true }
               end
      end
      { status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end

    service.sync!(actor: owner)

    expect(first.reload).to have_attributes(status: "pending", failure_message: "payroll_amount_changed")
    expect(second.reload).to have_attributes(status: "paid", failure_message: nil)
  end
end
