# frozen_string_literal: true

class PayrollMercuryUsdPayout < ApplicationRecord
  PRE_NETWORK_PHASE = "pre_network_v1"
  WIRE_PHASE = "network_possible_v1"
  STATUSES = %w[unsent pending_approval approved rejected cancelled sent failed reversed].freeze
  RECOVERY_KEY_PATTERN = "ach-[a-f0-9]{32}"

  self.filter_attributes += [:idempotency_key, :bank_details_digest, :recipient_digest]
  belongs_to :company
  belongs_to :payroll_run
  belongs_to :payroll_revision
  belongs_to :employment
  belongs_to :consultant_compensation
  belongs_to :prepared_by, class_name: "User"
  belongs_to :submitted_by, class_name: "User", optional: true
  after_update_commit :enqueue_consultant_invoice, if: :newly_sent?

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 1_000_000_000 }
  validates :currency, inclusion: { in: ["USD"] }
  validates :payment_method, inclusion: { in: ["ach"] }
  validates :environment, inclusion: { in: PayrollMercuryConnection::ENVIRONMENTS }
  validates :payout_status, inclusion: { in: STATUSES }
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :source_account_id, :mercury_recipient_id, format: { with: PayrollMercuryConnection::UUID }
  validates :account_mask, :bank_details_digest, :recipient_digest, :line_digest, presence: true

  scope :open, -> { where(released_at: nil) }

  def submission_unconfirmed?
    payout_status == "unsent" && provider_request_id.blank? && (submitted_at.present? || submitted_by_id.present?)
  end

  def pre_network_dispatch?
    environment == "sandbox" && dispatch_phase == PRE_NETWORK_PHASE && dispatch_fingerprint.present? &&
      submitted_at.present? && submitted_by_id.present? && payout_status == "unsent" && released_at.nil? &&
      provider_request_id.nil? && provider_transaction_id.nil? && request_status.nil? && transaction_status.nil? &&
      settled_at.nil? && failure_reason.nil? && !pto_reconciliation_required?
  end

  def request_conflicted?
    failure_reason == "provider_request_conflict"
  end

  def credit_confirmed?
    released_at.nil? && payout_status == "sent" && transaction_status == "sent" && settled_at.present? &&
      provider_request_id.present? && provider_transaction_id.present? && !request_conflicted?
  end

  def settled?
    credit_confirmed? && !pto_reconciliation_required?
  end

  private

    def newly_sent?
      settled? && (saved_change_to_payout_status? || saved_change_to_provider_transaction_id? || saved_change_to_transaction_status? ||
        saved_change_to_pto_reconciliation_required?(from: true, to: false))
    end

    def enqueue_consultant_invoice
      PayrollConsultantInvoiceIssueJob.enqueue_safely(payroll_run_id, employment_id)
    end
end
