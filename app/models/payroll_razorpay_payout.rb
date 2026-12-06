# frozen_string_literal: true

class PayrollRazorpayPayout < ApplicationRecord
  VALIDATION_STATUSES = %w[pending active invalid failed].freeze
  NAME_MATCHES = %w[pending matched review].freeze
  PAYOUT_STATUSES = %w[unsent queued pending processing processed failed rejected reversed cancelled].freeze
  NO_TRANSFER_STATUSES = %w[cancelled rejected].freeze
  ACTIVE_STATUS_RANK = { "pending" => 0, "queued" => 1, "processing" => 2, "processed" => 3 }.freeze

  belongs_to :company
  belongs_to :payroll_run
  belongs_to :payroll_revision
  belongs_to :employment
  belongs_to :consultant_compensation
  belongs_to :prepared_by, class_name: "User"
  belongs_to :submitted_by, class_name: "User", optional: true
  belongs_to :name_confirmed_by, class_name: "User", optional: true
  has_one :bank_credit, class_name: "PayrollIndiaCredit", dependent: :restrict_with_exception

  attr_readonly :company_id, :payroll_run_id, :payroll_revision_id, :employment_id,
    :consultant_compensation_id, :prepared_by_id, :amount_minor, :bank_details_digest,
    :account_mask, :idempotency_key, :source_context_digest

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :validation_status, inclusion: { in: VALIDATION_STATUSES }
  validates :name_match, inclusion: { in: NAME_MATCHES }
  validates :payout_status, inclusion: { in: PAYOUT_STATUSES }
  validates :idempotency_key, :bank_details_digest, :account_mask, presence: true

  scope :open, -> { where(released_at: nil) }
  scope :bank_activity, -> {
    where.not(payout_status: %w[unsent] + NO_TRANSFER_STATUSES)
      .or(where(payout_status: "unsent").where.not(submitted_at: nil))
      .or(where(payout_status: "unsent").where.not(dispatch_payload_digest: nil))
      .or(where.not(settled_at: nil))
      .or(where.not(credit_settled_at: nil))
      .or(where(id: PayrollIndiaCredit.where.not(payroll_razorpay_payout_id: nil).select(:payroll_razorpay_payout_id))).open
  }
  after_update_commit :enqueue_consultant_invoice,
    if: -> { saved_change_to_credit_settled_at? && credit_settled_at_before_last_save.nil? && credit_settled_at.present? }

  def self.source_digest(provider, account_number: provider&.payout_account_number.to_s)
    return unless provider&.id && provider.name == PaymentsProvider::RAZORPAY_PROVIDER

    mode = Payroll::RazorpayWrites.environment_for(provider.key_id)
    return unless mode && account_number.is_a?(String) && account_number.match?(/\A\d{5,30}\z/)

    key = ActiveRecord::Encryption.config.deterministic_key
    return unless key.is_a?(String) && key.present?

    payload = JSON.generate(["payroll_razorpay_payout_source:v1", provider.company_id, provider.id, mode, account_number])
    OpenSSL::HMAC.hexdigest("SHA256", key, payload)
  end

  def source_matches?(provider, account_number: provider&.payout_account_number.to_s)
    source_context_digest.present? && provider&.company_id == company_id &&
      source_context_digest == self.class.source_digest(provider, account_number:)
  end

  def provider_reference
    idempotency_key
  end

  def retryable?
    payout_status.in?(NO_TRANSFER_STATUSES) && !transfer_evidence?
  end

  def sent?
    submission_unknown? || razorpay_payout_id.present? || payout_status != "unsent"
  end

  def bank_credit_status
    return "reversed_review" if payout_status == "reversed"
    return unless payout_status == "processed"
    return "confirmed" if credit_settled_at.present?

    bank_credit ? "settlement_review" : "awaiting_confirmation"
  end

  def observe_provider_status!(external_id:, status:, failure_code:)
    return unless provider_transition_allowed?(status)

    update!(razorpay_payout_id: external_id, payout_status: status, failure_code:,
      settled_at: status == "processed" ? (settled_at || Time.current) : settled_at)
    if status == "reversed" && credit_settled_at.present?
      Payroll::PtoRecovery.returned!(payroll_run, employment_id, payroll_revision_id:)
    end
  end

  def submission_unknown?
    payout_status == "unsent" && submitted_at.present?
  end

  def provider_transition_allowed?(next_status)
    return false unless PAYOUT_STATUSES.include?(next_status) && !next_status.in?(["unsent", payout_status])
    return false if payout_status.in?(%w[cancelled rejected reversed])
    return next_status == "reversed" if payout_status.in?(%w[failed processed])
    return false if next_status == "rejected" && (payout_status == "processing" || transfer_evidence?)

    current_rank = ACTIVE_STATUS_RANK[payout_status]
    next_rank = ACTIVE_STATUS_RANK[next_status]
    !current_rank || !next_rank || next_rank > current_rank
  end

  private

    def transfer_evidence?
      settled_at.present? || credit_settled_at.present? || (persisted? && PayrollIndiaCredit.exists?(payroll_razorpay_payout_id: id))
    end

    def enqueue_consultant_invoice
      PayrollConsultantInvoiceIssueJob.enqueue_safely(payroll_run_id, employment_id)
    end
end
