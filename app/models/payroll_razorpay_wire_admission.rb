# frozen_string_literal: true

class PayrollRazorpayWireAdmission < ApplicationRecord
  belongs_to :dispatch, class_name: "PayrollRazorpayReplacementDispatch"
  belongs_to :approval, class_name: "PayrollRazorpayReplacementApproval"

  scope :active, -> { where(stopped_before_wire_at: nil) }
end
