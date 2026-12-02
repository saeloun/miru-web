# frozen_string_literal: true

class PayrollRazorpayPayout < ApplicationRecord
  VALIDATION_STATUSES = %w[pending active invalid failed].freeze
  NAME_MATCHES = %w[pending matched review].freeze
  PAYOUT_STATUSES = %w[unsent queued pending processing processed failed reversed cancelled].freeze
  ACTIVE_STATUS_RANK = { "pending" => 0, "queued" => 1, "processing" => 2, "processed" => 3 }.freeze

  belongs_to :company
  belongs_to :payroll_run
  belongs_to :payroll_revision
  belongs_to :employment
  belongs_to :consultant_compensation
  belongs_to :prepared_by, class_name: "User"
  belongs_to :submitted_by, class_name: "User", optional: true
  belongs_to :name_confirmed_by, class_name: "User", optional: true

  attr_readonly :company_id, :payroll_run_id, :payroll_revision_id, :employment_id,
    :consultant_compensation_id, :prepared_by_id, :amount_minor, :bank_details_digest,
    :account_mask, :idempotency_key

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :validation_status, inclusion: { in: VALIDATION_STATUSES }
  validates :name_match, inclusion: { in: NAME_MATCHES }
  validates :payout_status, inclusion: { in: PAYOUT_STATUSES }
  validates :idempotency_key, :bank_details_digest, :account_mask, presence: true

  scope :open, -> { where(released_at: nil) }
  scope :bank_activity, -> {
    where.not(payout_status: %w[unsent cancelled reversed])
      .or(where(payout_status: "unsent").where.not(submitted_at: nil))
      .or(where(payout_status: %w[cancelled reversed]).where.not(settled_at: nil)).open
  }

  def retryable?
    payout_status.in?(%w[cancelled reversed]) && settled_at.nil?
  end

  def sent?
    submission_unknown? || razorpay_payout_id.present? || payout_status != "unsent"
  end

  def submission_unknown?
    payout_status == "unsent" && submitted_at.present?
  end

  def provider_transition_allowed?(next_status)
    return false unless PAYOUT_STATUSES.include?(next_status) && !next_status.in?(["unsent", payout_status])
    return false if payout_status.in?(%w[cancelled reversed])
    return next_status == "reversed" if payout_status.in?(%w[failed processed])

    current_rank = ACTIVE_STATUS_RANK[payout_status]
    next_rank = ACTIVE_STATUS_RANK[next_status]
    !current_rank || !next_rank || next_rank > current_rank
  end
end
