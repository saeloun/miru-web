# frozen_string_literal: true

class PayrollMercuryUsdPayout < ApplicationRecord
  STATUSES = %w[unsent pending_approval approved rejected cancelled sent failed reversed].freeze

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

  def request_conflicted?
    failure_reason == "provider_request_conflict"
  end

  # The ACH request was accepted by Mercury and the transaction is marked sent.
  def settled?
    released_at.nil? && payout_status == "sent" && settled_at.present? && provider_request_id.present? && !request_conflicted?
  end

  private

    def newly_sent?
      saved_change_to_payout_status? && settled?
    end

    def enqueue_consultant_invoice
      PayrollConsultantInvoiceIssueJob.enqueue_safely(payroll_run_id, employment_id)
    end
end
