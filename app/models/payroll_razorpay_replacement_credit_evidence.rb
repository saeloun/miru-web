# frozen_string_literal: true

class PayrollRazorpayReplacementCreditEvidence < ApplicationRecord
  self.table_name = "payroll_razorpay_replacement_credit_evidence"
  self.filter_attributes += [:reference, :reference_digest, :receipt_descriptor, :receipt_blob_id, :provider_payout_id]
  encrypts :reference

  belongs_to :company
  belongs_to :dispatch, class_name: "PayrollRazorpayReplacementDispatch"
  belongs_to :wire_admission, class_name: "PayrollRazorpayWireAdmission"
  belongs_to :original_credit, class_name: "PayrollIndiaCredit"
  belongs_to :capture_revision, class_name: "PayrollRevision"
  belongs_to :actor, class_name: "User"
  belongs_to :receipt_blob, class_name: "ActiveStorage::Blob"

  def readonly?
    persisted?
  end

  def under_review?
    dispatch.reload.status != "processed"
  end

  def serializable_hash(options = nil)
    super.except("reference", "reference_digest", "receipt_descriptor", "receipt_blob_id", "provider_payout_id")
  end
end
