# frozen_string_literal: true

class PayrollRazorpayRecoveryDocument < ApplicationRecord
  KINDS = %w[provider_receipt bank_statement].freeze
  self.filter_attributes += [:details, :blob_id, :command_digest, :idempotency_key]

  belongs_to :company
  belongs_to :payroll_razorpay_payout
  belongs_to :payroll_revision
  belongs_to :reviewer, class_name: "User"
  belongs_to :blob, class_name: "ActiveStorage::Blob"

  serialize :details, coder: JSON, type: Hash
  encrypts :details

  def readonly?
    persisted?
  end

  def serializable_hash(options = nil)
    super.except("details", "blob_id", "command_digest", "idempotency_key")
  end
end
