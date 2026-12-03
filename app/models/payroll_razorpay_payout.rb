# frozen_string_literal: true

class PayrollRazorpayPayout < ApplicationRecord
  VALIDATION_STATUSES = %w[pending active invalid failed].freeze
  NAME_MATCHES = %w[pending matched review].freeze
  PAYOUT_STATUSES = %w[unsent queued pending processing processed failed reversed cancelled].freeze

  belongs_to :company
  belongs_to :payroll_run
  belongs_to :payroll_revision
  belongs_to :employment
  belongs_to :consultant_compensation
  belongs_to :prepared_by, class_name: "User"
  belongs_to :submitted_by, class_name: "User", optional: true
  belongs_to :name_confirmed_by, class_name: "User", optional: true

  after_update_commit :enqueue_consultant_invoice, if: :newly_processed?

  attr_readonly :company_id, :payroll_run_id, :payroll_revision_id, :employment_id,
    :consultant_compensation_id, :prepared_by_id, :amount_minor, :bank_details_digest,
    :account_mask, :idempotency_key

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :validation_status, inclusion: { in: VALIDATION_STATUSES }
  validates :name_match, inclusion: { in: NAME_MATCHES }
  validates :payout_status, inclusion: { in: PAYOUT_STATUSES }
  validates :idempotency_key, :bank_details_digest, :account_mask, presence: true

  scope :open, -> { where(released_at: nil) }
  scope :bank_activity, -> { open.where.not(payout_status: %w[unsent failed cancelled reversed]) }

  def retryable?
    payout_status.in?(%w[failed cancelled reversed])
  end

  def sent?
    razorpay_payout_id.present? || !payout_status.in?(%w[unsent failed])
  end

  private

    def newly_processed?
      saved_change_to_payout_status? && payout_status == "processed" && settled_at.present? && released_at.nil?
    end

    def enqueue_consultant_invoice
      PayrollConsultantInvoiceIssueJob.enqueue_safely(payroll_run_id, employment_id)
    end
end
