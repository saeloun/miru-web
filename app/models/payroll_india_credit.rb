# frozen_string_literal: true

class PayrollIndiaCredit < ApplicationRecord
  self.filter_attributes += [:reference, :reference_digest]
  encrypts :reference
  belongs_to :company
  belongs_to :payroll_india_handoff, optional: true
  belongs_to :payroll_razorpay_payout, optional: true
  belongs_to :actor, class_name: "User"
  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :credited_on, :reference, :reference_digest, presence: true
  validate :one_credit_source

  def readonly?
    persisted?
  end

  def serializable_hash(options = nil)
    super.except("reference", "reference_digest")
  end

  private

    def one_credit_source
      owners = [payroll_india_handoff, payroll_razorpay_payout].compact
      unless owners.one? && owners.first.company_id == company_id
        errors.add(:base, "Credit requires one payment source in the same company")
      end
    end
end
