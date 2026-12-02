# frozen_string_literal: true

class ValidateRazorpayCreditConstraints < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_index :payroll_india_credits, :payroll_razorpay_payout_id, unique: true,
      where: "payroll_razorpay_payout_id IS NOT NULL", algorithm: :concurrently, name: "payroll_india_credit_razorpay_payout"
    validate_foreign_key :payroll_india_credits, :payroll_razorpay_payouts
    validate_check_constraint :payroll_india_credits, name: "payroll_india_credit_one_source"
  end

  def down
    remove_index :payroll_india_credits, name: "payroll_india_credit_razorpay_payout", algorithm: :concurrently
  end
end
