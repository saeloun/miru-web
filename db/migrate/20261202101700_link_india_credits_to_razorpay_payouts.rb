# frozen_string_literal: true

class LinkIndiaCreditsToRazorpayPayouts < ActiveRecord::Migration[8.1]
  def change
    add_reference :payroll_india_credits, :payroll_razorpay_payout, index: false
    add_foreign_key :payroll_india_credits, :payroll_razorpay_payouts, validate: false
    change_column_null :payroll_india_credits, :payroll_india_handoff_id, true
    add_check_constraint :payroll_india_credits,
      "num_nonnulls(payroll_india_handoff_id, payroll_razorpay_payout_id) = 1", name: "payroll_india_credit_one_source", validate: false
    add_column :payroll_razorpay_payouts, :credit_settled_at, :datetime
  end
end
