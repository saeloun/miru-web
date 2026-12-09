# frozen_string_literal: true

class PayrollRazorpayReplacementPreparation < ApplicationRecord
  belongs_to :replacement_approval, class_name: "PayrollRazorpayReplacementApproval"
  belongs_to :original_payout, class_name: "PayrollRazorpayPayout"
  belongs_to :prepared_by, class_name: "User"

  def readonly?
    persisted?
  end
end
