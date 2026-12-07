# frozen_string_literal: true

class Payroll::RazorpayReplacementReceiptRecoveryJob < ApplicationJob
  BATCH_SIZE = 25
  MINIMUM_AGE = 2.hours
  RETRY_DELAY = 1.hour
  NEXT_ATTEMPT_KEY = "miru_razorpay_replacement_receipt_next_attempt"
  STAGED_KEY_SQL = "active_storage_blobs.key LIKE '#{Payroll::RazorpayReplacementCreditEvidence::STAGED_RECEIPT_PREFIX}%'".freeze
  STAGED_METADATA_SQL = "(CASE WHEN #{STAGED_KEY_SQL} THEN active_storage_blobs.metadata::jsonb END)".freeze
  NEXT_ATTEMPT_AT_SQL = <<~SQL.squish.freeze
    CASE jsonb_typeof(#{STAGED_METADATA_SQL} -> '#{NEXT_ATTEMPT_KEY}')
    WHEN 'number' THEN (#{STAGED_METADATA_SQL} ->> '#{NEXT_ATTEMPT_KEY}')::numeric
    ELSE EXTRACT(EPOCH FROM active_storage_blobs.created_at)
    END
  SQL

  def perform
    now = Time.current
    due = eligible_receipts(now)
    receipts = Payroll::RazorpayReplacementCreditEvidence
    due.unattached.where.not(id: PayrollRazorpayReplacementCreditEvidence.select(:receipt_blob_id))
      .order(Arel.sql(NEXT_ATTEMPT_AT_SQL), :id).limit(BATCH_SIZE).pluck(:id).each do |blob_id|
        next unless schedule_retry(due, blob_id, now + RETRY_DELAY)

        receipts.discard_staged_receipt(blob_id, older_than: now - MINIMUM_AGE)
      rescue StandardError => error
        Rails.logger.warn({ event: "razorpay_replacement_receipt_recovery_failed", blob_id:, error_class: error.class.name }.to_json)
      end
  end

  private

    def eligible_receipts(now)
      receipts = Payroll::RazorpayReplacementCreditEvidence
      ActiveStorage::Blob.where(created_at: ..(now - MINIMUM_AGE))
        .where(STAGED_KEY_SQL)
        .where("#{STAGED_METADATA_SQL} @> ?", { receipts::STAGED_RECEIPT => true }.to_json)
        .where("#{NEXT_ATTEMPT_AT_SQL} <= ?", now.to_i)
    end

    def schedule_retry(due, blob_id, retry_at)
      due.where(id: blob_id).update_all([
        "metadata = jsonb_set(metadata::jsonb, '{#{NEXT_ATTEMPT_KEY}}', to_jsonb(?::bigint))::text", retry_at.to_i
      ]) == 1
    end
end
