# frozen_string_literal: true

class PayrollContractorPayment < ApplicationRecord
  STATUSES = %w[unknown rejected pending paid deleted].freeze
  PURPOSES = %w[
    professional-services technical-services commission interest contractor-ind contractor-other
    rent-land rent-plan reimb-no-tds
  ].freeze

  belongs_to :company
  belongs_to :employment
  belongs_to :created_by, class_name: "User"

  attr_readonly :company_id, :employment_id, :created_by_id, :amount_minor, :tax_minor, :purpose,
    :execute_on, :reference_token

  validates :amount_minor, numericality: { only_integer: true, greater_than: 0 }
  validates :tax_minor, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :purpose, inclusion: { in: PURPOSES }
  validates :status, inclusion: { in: STATUSES }
  validates :reference_token, presence: true, length: { maximum: 64 }
  validates :remarks, length: { maximum: 500 }, allow_blank: true
  validates :failure_message, length: { maximum: 300 }, allow_blank: true
end
