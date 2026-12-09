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

  describe "provider status observations" do
    include_context "approved mercury consultant payroll"

    let(:revision) do
      workflow.revise!(actor: accounts, payload: synthetic_payload, idempotency_key: "payout-status-revision", expected_digest: nil)
    end
    let(:payout) do
      described_class.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        consultant_compensation: employment.consultant_compensations.last, prepared_by: owner, amount_minor: net_minor,
        bank_details_digest: "a" * 64, account_mask: "••••9012", idempotency_key: SecureRandom.uuid,
        payout_status: "pending", submitted_at: 1.minute.ago)
    end

    def observe(status, failure_code: nil)
      payout.with_lock { payout.observe_provider_status!(external_id: "pout_synthetic", status:, failure_code:) }
      payout.reload
    end

    it "stores authoritative rejection before transfer evidence and permits a fresh payout" do
      expect(observe("rejected").payout_status).to eq("rejected")
      expect(observe("processing").payout_status).to eq("rejected")
      expect(payout).to be_retryable
      expect(described_class.bank_activity).not_to exist(id: payout.id)
    end

    it "retains an authoritative cancellation before transfer evidence" do
      expect(observe("cancelled").payout_status).to eq("cancelled")
      expect(payout).to be_retryable
      expect(described_class.bank_activity).not_to exist(id: payout.id)
    end

    it "keeps a generic failure held even if its legacy description looks like a rejection" do
      expect(observe("failed", failure_code: "rejected").payout_status).to eq("failed")
      expect(observe("rejected").payout_status).to eq("failed")
      expect(payout).not_to be_retryable
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "ignores a stale rejection after processing begins" do
      expect(observe("processing").payout_status).to eq("processing")
      expect(observe("rejected").payout_status).to eq("processing")
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "ignores a stale cancellation after processing begins" do
      expect(observe("processing").payout_status).to eq("processing")
      expect(observe("cancelled").payout_status).to eq("processing")
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "ignores a stale rejection after processing completes" do
      settled_at = observe("processed").settled_at

      expect(observe("rejected")).to have_attributes(payout_status: "processed", settled_at:)
      expect(payout).not_to be_retryable
    end

    it "ignores rejection when a bank credit is already recorded" do
      PayrollIndiaCredit.create!(company:, payroll_razorpay_payout_id: payout.id, actor: accounts,
        amount_minor: net_minor, credited_on: Date.current, reference: "Synthetic transfer", reference_digest: "b" * 64)

      expect(observe("rejected").payout_status).to eq("pending")
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "ignores rejection when only a settlement marker remains" do
      payout.update_columns(credit_settled_at: Time.current)

      expect(observe("rejected").payout_status).to eq("pending")
      expect(payout.credit_settled_at).to be_present
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "keeps a reversal seen before processing completion under review without creating a settlement timestamp" do
      expect(observe("reversed")).to have_attributes(payout_status: "reversed", settled_at: nil, bank_credit_status: "reversed_review")
      expect(observe("processed")).to have_attributes(payout_status: "reversed", settled_at: nil)
      expect(payout).not_to be_retryable
      expect(described_class.bank_activity).to exist(id: payout.id)
    end

    it "retains a real settlement timestamp when a processed payout reverses" do
      settled_at = observe("processed").settled_at

      expect(observe("reversed")).to have_attributes(payout_status: "reversed", settled_at:, bank_credit_status: "reversed_review")
      expect(payout).not_to be_retryable
      expect(described_class.bank_activity).to exist(id: payout.id)
    end
  end
end
