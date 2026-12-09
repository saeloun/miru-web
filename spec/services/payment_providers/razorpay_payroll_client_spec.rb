# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentProviders::RazorpayPayrollClient do
  let(:provider) do
    build(:payments_provider, name: PaymentsProvider::RAZORPAY_PROVIDER, settings: {}).tap do |record|
      record.payroll_api_id = "2631"
      record.payroll_api_key = "synthetic-payroll-key"
    end
  end
  let(:client) { described_class.new(provider:) }

  around { |example| VCR.turned_off { example.run } }

  it "creates a contractor payment with the Payroll API id and key in the body" do
    request = stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").with(body: {
      auth: { id: 2631, key: "synthetic-payroll-key" },
      request: { type: "contractor-payment", "sub-type": "create" },
      data: { to: "contractor@example.com", amount: 2000, tax: 360 }
    }).to_return(status: 200, body: { status: "ok", "payment-id": 13908 }.to_json, headers: { "Content-Type" => "application/json" })

    expect(client.create_payment(to: "contractor@example.com", amount: 2000, tax: 360)).to include("payment-id" => 13908)
    expect(request).to have_been_requested.once
  end

  it "rejects a client error without returning the API key" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return(
      status: 400, body: { message: "bad key synthetic-payroll-key" }.to_json, headers: { "Content-Type" => "application/json" }
    )

    expect { client.pending_payments }.to raise_error(described_class::Rejected, "RazorpayX Payroll rejected the contractor payment")
  end

  it "leaves a timeout unconfirmed" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_timeout

    expect { client.payment_status(13908) }.to raise_error(described_class::Error, "RazorpayX Payroll request could not be confirmed")
  end

  it "requires status ok for delete_payment and treats malformed responses as unconfirmed" do
    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_return(
      status: 200, body: { paid: false }.to_json, headers: { "Content-Type" => "application/json" }
    )

    expect { client.delete_payment(13908) }.to raise_error(described_class::Error, "RazorpayX Payroll request could not be confirmed")

    stub_request(:post, "https://payroll.razorpay.com/api/contractorPayment").to_raise(Net::HTTPBadResponse.new("bad"))

    expect { client.payment_status(13908) }.to raise_error(described_class::Error, "RazorpayX Payroll request could not be confirmed")
  end
end
