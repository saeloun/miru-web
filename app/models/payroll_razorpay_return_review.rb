# frozen_string_literal: true

class PayrollRazorpayReturnReview < ApplicationRecord
  self.filter_attributes += [:reason, :details]

  belongs_to :company
  belongs_to :payroll_razorpay_payout
  belongs_to :review_revision, class_name: "PayrollRevision"
  belongs_to :actor, class_name: "User"

  serialize :details, coder: JSON, type: Hash
  encrypts :reason, :details

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :reason, presence: true, length: { maximum: 1000 }
  validates :details, presence: true

  def readonly?
    persisted?
  end

  def serializable_hash(options = nil)
    super.except("reason", "details")
  end
end
