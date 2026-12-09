# frozen_string_literal: true

class Payroll::RazorpayReplacementReceiptCleanupJob < ApplicationJob
  retry_on StandardError, wait: :polynomially_longer, attempts: 5

  def self.enqueue_safely(blob_id)
    perform_later(blob_id)
  rescue StandardError => error
    Rails.logger.warn({ event: "razorpay_replacement_receipt_cleanup_enqueue_failed", blob_id:, error_class: error.class.name }.to_json)
  end

  def perform(blob_id)
    Payroll::RazorpayReplacementCreditEvidence.discard_staged_receipt(blob_id)
  end
end
