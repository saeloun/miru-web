# frozen_string_literal: true

class PayrollRazorpayReplacementApproval < ApplicationRecord
  belongs_to :company
  belongs_to :return_review, class_name: "PayrollRazorpayReturnReview"
  belongs_to :payroll_revision
  belongs_to :accounts_approval, class_name: "PayrollApproval"
  belongs_to :final_approval, class_name: "PayrollApproval"

  def readonly?
    persisted?
  end
end
