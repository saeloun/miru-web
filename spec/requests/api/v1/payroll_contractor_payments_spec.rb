# frozen_string_literal: true

require "rails_helper"

RSpec.describe "RazorpayX Payroll contractor payments", type: :request do
  let(:company) { create(:company) }
  let(:owner) { create(:user, current_workspace: company) }
  let(:consultant_user) { create(:user, current_workspace: company, email: "contractor@example.com") }
  let(:employment) { create(:employment, company:, user: consultant_user, resigned_at: nil) }

  before do
    stub_request(:get, %r{\Ahttps://api\.pwnedpasswords\.com/}).to_return(status: 200, body: "")
    create(:employment, company:, user: owner, resigned_at: nil)
    owner.add_role(:owner, company)
    enable_synthetic_payroll(company.id)
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: "Synthetic Entity",
      change_reason: "Synthetic India terms")
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER).tap do |record|
      record.update!(payroll_api_id: "2631", payroll_api_key: "synthetic-payroll-key")
    end
    sign_in owner
  end

  around { |example| VCR.turned_off { example.run } }

  it "returns the created payment without the Payroll API key" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return(
      status: 200, body: { status: "ok", "payment-id": 13908 }.to_json, headers: { "Content-Type" => "application/json" }
    )

    post api_v1_payroll_contractor_payments_path, params: {
      company_id: company.id,
      contractor_payment: { employment_id: employment.id, amount: "2000.50", tax: "0", purpose: "technical-services",
        execute_on: "2026-12-20", remarks: "API fee" }
    }, as: :json

    expect(response).to have_http_status(:created)
    payment = json_response.dig("contractor_payments", "payments", 0)
    expect(payment.values_at("status", "provider_payment_id", "amount_minor", "tax_minor")).to eq(["pending", "13908", 200_050, 0])
    expect(response.body).not_to include("synthetic-payroll-key")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
  end

  it "returns updated contractor payments when deletion discovers the payment is already paid" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return(
      status: 200, body: { amount: "2000.50", tax: "0.00", paid: true }.to_json, headers: { "Content-Type" => "application/json" }
    )
    payment = PayrollContractorPayment.create!(
      company:, employment:, created_by: owner, provider_payment_id: 9_007_199_254_740_993,
      amount_minor: 200_050, tax_minor: 0, purpose: "technical-services", execute_on: Date.new(2026, 12, 20),
      reference_token: "miru-paid-test", status: "pending"
    )

    delete api_v1_payroll_contractor_payment_path(payment), params: { company_id: company.id }, as: :json

    expect(response).to have_http_status(422)
    expect(json_response["codes"]).to eq(["already_paid"])
    updated = json_response.dig("contractor_payments", "payments", 0)
    expect(updated.values_at("status", "provider_payment_id")).to eq(["paid", "9007199254740993"])
  end

  it "does not let an admin create a contractor payment" do
    admin = create(:user, current_workspace: company)
    create(:employment, company:, user: admin, resigned_at: nil)
    admin.add_role(:admin, company)
    sign_in admin

    post api_v1_payroll_contractor_payments_path, params: {
      company_id: company.id,
      contractor_payment: { employment_id: employment.id, amount: "10", tax: "0", purpose: "reimb-no-tds", execute_on: "2026-12-20" }
    }, as: :json

    expect(response).to have_http_status(:forbidden)
    expect(PayrollContractorPayment.count).to eq(0)
  end
end
