# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollRazorpayPayout do
  it "preserves the funding source binding when the session key changes" do
    provider = create(:payments_provider, name: PaymentsProvider::RAZORPAY_PROVIDER,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    original_digest = described_class.source_digest(provider)
    allow(Rails.application).to receive(:key_generator).and_return(ActiveSupport::KeyGenerator.new("new-session-secret"))

    expect(original_digest).to match(/\A[0-9a-f]{64}\z/)
    expect(described_class.source_digest(provider)).to eq(original_digest)
    allow(ActiveRecord::Encryption.config).to receive(:deterministic_key).and_return(nil)
    expect(described_class.source_digest(provider)).to be_nil
  end
end
