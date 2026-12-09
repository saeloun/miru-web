# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryUsd do
  let(:details) do
    { "bank_account_name" => "Synthetic Consultant", "bank_account_number" => "1234567890",
      "bank_routing_number" => "021000021", "bank_account_type" => "checking",
      "bank_account_currency" => "USD", "bank_country" => "US" }
  end

  it "accepts a complete US checking profile and ignores India wire fields" do
    expect(described_class.bank_complete?(details.merge("bank_ifsc" => ""))).to be(true)
    expect(described_class.bank_digest(details)).to eq(described_class.bank_digest(details.merge("bank_swift" => "SYNTINBBXXX")))
  end

  it "rejects a routing number that is not nine digits" do
    expect(described_class.bank_complete?(details.merge("bank_routing_number" => "21000021"))).to be(false)
  end
end
