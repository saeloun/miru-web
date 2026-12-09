# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Interrupted Razorpay replacement receipt recovery" do
  def upload_blob(age:, reserved_key: true, marked: true)
    key = "payroll/razorpay-replacement-receipts/#{SecureRandom.base58(28)}" if reserved_key
    metadata = { "miru_razorpay_replacement_receipt" => true } if marked
    blob = ActiveStorage::Blob.create_and_upload!(key:, io: StringIO.new("%PDF-1.4\n% Synthetic receipt"),
      filename: "replacement-credit.pdf", content_type: "application/pdf", metadata:, identify: false)
    blob.update_column(:created_at, age.ago)
    blob
  end

  it "cleans only aged, server-marked interrupted uploads and preserves other files" do
    expired = upload_blob(age: 3.hours)
    expired.update!(metadata: expired.metadata.merge(Payroll::RazorpayReplacementReceiptRecoveryJob::NEXT_ATTEMPT_KEY => "not a timestamp"))
    missing = upload_blob(age: 3.hours)
    missing.service.delete(missing.key)
    recent = upload_blob(age: 10.minutes)
    unmarked = upload_blob(age: 3.hours, marked: false)
    forged = upload_blob(age: 3.hours, reserved_key: false)
    malformed = upload_blob(age: 3.hours, reserved_key: false)
    ActiveStorage::Blob.where(id: malformed.id).update_all(["metadata = ?", '{"truncated":'])
    attached = upload_blob(age: 3.hours)
    ActiveStorage::Attachment.create!(record: create(:company), name: "synthetic_receipt", blob: attached)

    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now

    [expired, missing].each do |blob|
      expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
      expect(blob.service.exist?(blob.key)).to be(false)
    end
    [recent, unmarked, forged, malformed, attached].each do |blob|
      expect(ActiveStorage::Blob.exists?(blob.id)).to be(true)
      expect(blob.service.exist?(blob.key)).to be(true)
    end
  end

  it "bounds each batch and keeps a failed object deletion retryable" do
    stub_const("Payroll::RazorpayReplacementReceiptRecoveryJob::BATCH_SIZE", 1)
    freeze_time
    interrupted = upload_blob(age: 4.hours)
    next_receipt = upload_blob(age: 3.hours)
    attempts = 0
    allow(interrupted.service).to receive(:delete).and_wrap_original do |delete, key|
      attempts += 1 if key == interrupted.key
      raise IOError, "Synthetic object deletion failure" if key == interrupted.key && attempts == 1

      delete.call(key)
    end

    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(ActiveStorage::Blob.exists?(interrupted.id)).to be(true)
    expect(interrupted.service.exist?(interrupted.key)).to be(true)
    expect(ActiveStorage::Blob.exists?(next_receipt.id)).to be(true)

    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(ActiveStorage::Blob.exists?(interrupted.id)).to be(true)
    expect(attempts).to eq(1)
    expect(ActiveStorage::Blob.exists?(next_receipt.id)).to be(false)
    expect(next_receipt.service.exist?(next_receipt.key)).to be(false)

    travel 1.hour
    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(ActiveStorage::Blob.exists?(interrupted.id)).to be(false)
    expect(interrupted.service.exist?(interrupted.key)).to be(false)
    expect(attempts).to eq(2)
  ensure
    travel_back
  end

  it "cleans newer receipts while older failures stay visible and retryable" do
    stub_const("Payroll::RazorpayReplacementReceiptRecoveryJob::BATCH_SIZE", 2)
    freeze_time
    blocked = [upload_blob(age: 6.hours), upload_blob(age: 5.hours)]
    blocked.first.update!(metadata: blocked.first.metadata.merge("synthetic_keep" => true))
    healthy = [upload_blob(age: 4.hours), upload_blob(age: 3.hours)]
    attempts = Hash.new(0)
    allow(blocked.first.service).to receive(:delete).and_wrap_original do |delete, key|
      attempts[key] += 1
      raise IOError, "Synthetic storage failure" if blocked.any? { |blob| blob.key == key }

      delete.call(key)
    end
    allow(Rails.logger).to receive(:warn).and_call_original

    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(ActiveStorage::Blob.where(id: healthy.map(&:id)).count).to eq(2)
    expect(blocked.first.reload.metadata).to include("synthetic_keep" => true)
    travel 1.hour
    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    expect(ActiveStorage::Blob.where(id: healthy.map(&:id))).to be_empty
    expect(ActiveStorage::Blob.where(id: blocked.map(&:id)).count).to eq(2)
    expect(blocked.map { |blob| attempts.fetch(blob.key) }).to eq([1, 1])

    travel 1.hour
    Payroll::RazorpayReplacementReceiptRecoveryJob.perform_now
    blocked.each do |blob|
      expect(attempts.fetch(blob.key)).to eq(2)
      expect(blob.service.exist?(blob.key)).to be(true)
      warning = { event: "razorpay_replacement_receipt_recovery_failed", blob_id: blob.id, error_class: "IOError" }.to_json
      expect(Rails.logger).to have_received(:warn).with(warning).twice
    end
  ensure
    travel_back
  end
end
