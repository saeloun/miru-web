# frozen_string_literal: true

class PayrollRazorpayReplacementDispatch < ApplicationRecord
  OBSERVED_STATUSES = %w[pending queued processing processed failed rejected reversed cancelled].freeze
  PROVIDER_TRANSITIONS = {
    "submission_unknown" => OBSERVED_STATUSES,
    "pending" => %w[queued processing processed failed rejected reversed cancelled],
    "queued" => %w[processing processed failed rejected reversed cancelled],
    "processing" => %w[processed failed reversed],
    "processed" => %w[reversed],
    "failed" => %w[reversed]
  }.transform_values(&:freeze).freeze

  belongs_to :preparation, class_name: "PayrollRazorpayReplacementPreparation"
  belongs_to :claimed_by, class_name: "User"

  attr_readonly :preparation_id, :claimed_by_id, :amount_minor, :source_context_digest, :fund_account_id, :payload_digest, :claimed_at,
    :wire_admission_enabled

  def self.provider_transition_allowed?(previous, observed)
    (PROVIDER_TRANSITIONS[previous] || []).include?(observed)
  end

  def wire_admission_pending?
    wire_admission_enabled? && status == "submission_unknown" && provider_payout_id.nil? &&
      !PayrollRazorpayWireAdmission.active.exists?(dispatch_id: id)
  end

  def observe_provider_status!(provider_id, observed)
    return if provider_payout_id.present? && provider_payout_id != provider_id
    return unless self.class.provider_transition_allowed?(status, observed)

    update!(provider_payout_id: provider_id, status: observed)
  end
end
