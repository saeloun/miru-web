# frozen_string_literal: true

require "openssl"
require "rails_helper"

RSpec.describe PaymentProviders::RazorpayPayoutWebhookFulfillment do
  let(:company) { create(:india_company, base_currency: "INR") }
  let(:client) { create(:client, company:, currency: "INR") }
  let(:invoice) { create(:invoice, company:, client:, currency: "INR", status: "paid") }
  let(:payment) { create(:payment, invoice:, transaction_type: :razorpay, payment_currency: "INR") }
  let!(:provider) do
    create(
      :payments_provider,
      company:,
      name: PaymentsProvider::RAZORPAY_PROVIDER,
      enabled: true,
      connected: true,
      settings: {
        key_id: "rzp_test_123",
        key_secret: "secret",
        webhook_secret: "webhook_secret",
        payouts_enabled: true,
        payout_account_number: "7878780080316316",
        payout_upi_id: "vendor@upi"
      }
    )
  end
  let!(:payout) { create(:razorpay_payout, payment:, status: :processing, external_id: "pout_test_123") }
  let(:payload) do
    {
      event: "payout.processed",
      payload: {
        payout: {
          entity: {
            id: "pout_test_123",
            status: "processed",
            processed_at: Time.zone.local(2026, 4, 29, 12, 0, 0).to_i,
            failure_reason: nil
          }
        }
      }
    }.to_json
  end

  it "updates the local payout status when the signature is valid" do
    fulfillment = described_class.new(payload:, signature: sign(payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_processed
    expect(payout.processed_at).to be_present
  end

  it "rechecks the payout transition after acquiring the lock" do
    allow(RazorpayPayout).to receive(:find_by).and_return(payout)
    expect(payout).to receive(:with_lock) do |&block|
      payout.update_columns(status: RazorpayPayout.statuses.fetch("processed"))
      payout.reload
      block.call
    end

    fulfillment = described_class.new(payload:, signature: sign(payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_processed
    expect(payout.raw_response).to eq({})
  end

  it "ignores payout.updated deliveries that would regress status" do
    updated_payload = JSON.parse(payload)
    updated_payload["event"] = "payout.updated"
    updated_payload["payload"]["payout"]["entity"]["status"] = "queued"
    updated_payload["payload"]["payout"]["entity"]["processed_at"] = nil
    updated_payload = updated_payload.to_json

    fulfillment = described_class.new(payload: updated_payload, signature: sign(updated_payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_processing
    expect(payout.raw_response).to eq({})
  end

  it "normalizes rejected payout.updated webhook deliveries to failed" do
    updated_payload = JSON.parse(payload)
    updated_payload["event"] = "payout.updated"
    updated_payload["payload"]["payout"]["entity"]["status"] = "rejected"
    updated_payload["payload"]["payout"]["entity"]["failure_reason"] = "Beneficiary bank rejected payout"
    updated_payload = updated_payload.to_json

    fulfillment = described_class.new(payload: updated_payload, signature: sign(updated_payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_failed
    expect(payout.failure_reason).to eq("Beneficiary bank rejected payout")
  end

  it "stores nested status detail descriptions as the failure reason" do
    failed_payload = JSON.parse(payload)
    failed_payload["event"] = "payout.failed"
    failed_payload["payload"]["payout"]["entity"]["status"] = "failed"
    failed_payload["payload"]["payout"]["entity"]["failure_reason"] = nil
    failed_payload["payload"]["payout"]["entity"]["status_details"] = { "description" => "UPI handle is invalid" }
    failed_payload = failed_payload.to_json

    fulfillment = described_class.new(payload: failed_payload, signature: sign(failed_payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_failed
    expect(payout.failure_reason).to eq("UPI handle is invalid")
  end

  it "allows a processed payout to transition to reversed" do
    payout.update!(status: :processed)
    reversed_payload = JSON.parse(payload)
    reversed_payload["event"] = "payout.reversed"
    reversed_payload["payload"]["payout"]["entity"]["status"] = "reversed"
    reversed_payload = reversed_payload.to_json

    fulfillment = described_class.new(payload: reversed_payload, signature: sign(reversed_payload))

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_reversed
  end

  it "ignores unsupported payout events without mutating the payout" do
    unsupported_payload = JSON.parse(payload)
    unsupported_payload["event"] = "fund_account.created"
    unsupported_payload = unsupported_payload.to_json

    fulfillment = described_class.new(payload: unsupported_payload, signature: "not-checked")

    expect(fulfillment.process).to be(true)
    expect(payout.reload).to be_processing
    expect(payout.raw_response).to eq({})
  end

  it "rejects malformed payout payloads" do
    fulfillment = described_class.new(payload: "{bad-json", signature: "bad")

    expect(fulfillment.process).to be(false)
    expect(fulfillment.error).to eq("Invalid Razorpay webhook payload")
    expect(payout.reload).to be_processing
  end

  describe "a payroll salary payout" do
    let(:salary) do
      PayrollRazorpayPayout.new(id: 41, company:, payout_status: "processing", amount_minor: 10_000,
        razorpay_payout_id: "pout_salary", idempotency_key: SecureRandom.uuid, validated_fund_account_id: "fa_fixture",
        source_context_digest: "bound")
    end
    let(:salary_payload) do
      JSON.parse(payload).tap do |body|
        body.dig("payload", "payout", "entity").merge!("id" => "pout_salary", "amount" => 10_000,
          "currency" => "INR", "reference_id" => salary.idempotency_key, "mode" => "NEFT", "purpose" => "salary",
          "fund_account_id" => salary.validated_fund_account_id)
      end
    end

    before do
      allow(PayrollRazorpayPayout).to receive(:find_by).with(razorpay_payout_id: "pout_salary").and_return(salary)
      run = instance_double(PayrollRun)
      allow(run).to receive(:with_lock).and_yield
      allow(salary).to receive(:payroll_run).and_return(run)
      allow(salary).to receive(:lock!)
      allow(salary).to receive(:source_matches?).with(provider).and_return(true)
    end

    it "updates the salary payout while leaving the invoice payout alone" do
      expect(salary).to receive(:update!).with(hash_including(payout_status: "processed"))

      body = salary_payload.to_json
      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
      expect(payout.reload).to be_processing
    end

    it "does not move a processing salary payout backward when a queued event arrives late" do
      salary_payload["event"] = "payout.queued"
      salary_payload.dig("payload", "payout", "entity")["status"] = "queued"
      expect(salary).not_to receive(:update!)

      body = salary_payload.to_json
      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
    end

    it "preserves the definitive rejection of a pending salary approval" do
      salary.payout_status = "pending"
      salary_payload["event"] = "payout.rejected"
      salary_payload.dig("payload", "payout", "entity")["status"] = "rejected"
      expect(salary).to receive(:update!).with(hash_including(payout_status: "rejected"))

      body = salary_payload.to_json
      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
    end

    it "preserves a salary rejection when the generic update arrives before the dedicated event" do
      salary.payout_status = "pending"
      salary_payload.dig("payload", "payout", "entity")["status"] = "rejected"
      expect(salary).to receive(:update!).once.with(hash_including(payout_status: "rejected")) do |attributes|
        salary.assign_attributes(attributes)
      end

      %w[payout.updated payout.rejected].each do |event|
        salary_payload["event"] = event
        body = salary_payload.to_json
        expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
        expect(salary.payout_status).to eq("rejected")
      end
    end

    it "keeps the explicit processed event authoritative over a conflicting payload status" do
      salary.payout_status = "pending"
      salary_payload["event"] = "payout.processed"
      salary_payload.dig("payload", "payout", "entity")["status"] = "rejected"
      expect(salary).to receive(:update!).with(hash_including(payout_status: "processed"))

      body = salary_payload.to_json
      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
    end

    it "rejects a signed event that identifies a different approved amount" do
      salary_payload.dig("payload", "payout", "entity")["amount"] = 9000
      expect(salary).not_to receive(:update!)

      body = salary_payload.to_json
      fulfillment = described_class.new(payload: body, signature: sign(body))
      expect(fulfillment.process).to be(false)
      expect(fulfillment.error).to include("does not match the approved payment")
    end

    it "records a return after outgoing payouts were paused" do
      provider.update!(enabled: false)
      salary.payout_status = "processed"
      salary_payload["event"] = "payout.reversed"
      salary_payload.dig("payload", "payout", "entity")["status"] = "reversed"
      expect(salary).to receive(:update!).with(hash_including(payout_status: "reversed"))

      body = salary_payload.to_json
      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
    end
  end

  context "when a salary payout was submitted" do
    include_context "approved mercury consultant payroll"

    around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

    let(:unresolved) do
      terms = ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1),
        monthly_fee: 62_500, hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india",
        legal_entity_name: legal_name, change_reason: "Synthetic India funding")
      configure_synthetic_pto_policy
      record_synthetic_pto_treatment
      revision = approve_revision
      PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: revision, employment:,
        consultant_compensation: terms, prepared_by: owner, submitted_by: owner, amount_minor: 6_250_000,
        bank_details_digest: synthetic_india_bank_digest, account_mask: "••••1234", idempotency_key: SecureRandom.uuid,
        source_context_digest: PayrollRazorpayPayout.source_digest(provider), validated_fund_account_id: "fa_fixture",
        submitted_at: Time.current, validation_status: "active", name_match: "matched")
    end

    let(:held_payload) do
      JSON.parse(payload).tap do |body|
        body.dig("payload", "payout", "entity").merge!("id" => "pout_recovered", "amount" => unresolved.amount_minor,
          "currency" => "INR", "reference_id" => unresolved.provider_reference, "mode" => "NEFT", "purpose" => "salary",
          "fund_account_id" => unresolved.validated_fund_account_id)
      end
    end

    it "learns the original provider ID from the matched signed event and accepts replay without another attempt" do
      body = held_payload.to_json

      2.times { expect(described_class.new(payload: body, signature: sign(body)).process).to be(true) }
      expect(unresolved.reload).to have_attributes(razorpay_payout_id: "pout_recovered", payout_status: "processed")
      expect(PayrollRazorpayPayout.bank_activity.where(payroll_run: run).count).to eq(1)
    end

    it "retains the hold if the event's fund account differs from the validated beneficiary" do
      held_payload.dig("payload", "payout", "entity")["fund_account_id"] = "fa_other"
      body = held_payload.to_json

      expect(described_class.new(payload: body, signature: sign(body)).process).to be(false)
      expect(unresolved.reload.razorpay_payout_id).to be_nil
      expect(unresolved).to be_submission_unknown
    end

    it "retains the hold if the provider funding account changed after submission" do
      body = held_payload.to_json
      provider.update!(settings: provider.settings.merge("payout_account_number" => "00000009876"))

      expect(described_class.new(payload: body, signature: sign(body)).process).to be(false)
      expect(unresolved.reload.razorpay_payout_id).to be_nil
      expect(unresolved).to be_submission_unknown
    end

    %w[rejected cancelled].product(["processing", "processed", nil]).each do |event_status, entity_status|
      it "keeps a pending payout held for a #{event_status} event with entity status #{entity_status.inspect}" do
        unresolved.update!(razorpay_payout_id: "pout_recovered", payout_status: "pending")
        held_payload["event"] = "payout.#{event_status}"
        held_payload.dig("payload", "payout", "entity")["status"] = entity_status
        body = held_payload.to_json

        expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
        expect(unresolved.reload.payout_status).to eq("pending")
        expect(unresolved).not_to be_retryable
        expect(unresolved.released_at).to be_nil
      end
    end

    it "records a reversal for a known processing payout after the funding account changes" do
      unresolved.update!(razorpay_payout_id: "pout_recovered", payout_status: "processing")
      provider.update!(settings: provider.settings.merge("payout_account_number" => "00000009876"))
      expect(unresolved.source_matches?(provider)).to be(false)
      held_payload["event"] = "payout.reversed"
      held_payload.dig("payload", "payout", "entity")["status"] = "reversed"
      body = held_payload.to_json

      expect(described_class.new(payload: body, signature: sign(body)).process).to be(true)
      expect(unresolved.reload).to have_attributes(razorpay_payout_id: "pout_recovered", payout_status: "reversed", released_at: nil)
    end
  end

  it "rejects webhook deliveries for unknown payout ids" do
    missing_payout_payload = JSON.parse(payload)
    missing_payout_payload["payload"]["payout"]["entity"]["id"] = "pout_missing"
    missing_payout_payload = missing_payout_payload.to_json

    fulfillment = described_class.new(payload: missing_payout_payload, signature: sign(missing_payout_payload))

    expect(fulfillment.process).to be(false)
    expect(fulfillment.error).to eq("Razorpay payout not found")
    expect(payout.reload).to be_processing
  end

  it "rejects invalid signatures" do
    fulfillment = described_class.new(payload:, signature: "bad")

    expect(fulfillment.process).to be(false)
    expect(fulfillment.error).to eq("Invalid Razorpay webhook signature")
    expect(fulfillment.error_code).to eq(:invalid_signature)
    expect(payout.reload).to be_processing
  end

  def sign(body)
    OpenSSL::HMAC.hexdigest("SHA256", "webhook_secret", body)
  end
end
