# frozen_string_literal: true

class BindPayrollRazorpayPayoutSources < ActiveRecord::Migration[8.1]
  def change
    add_column :payroll_razorpay_payouts, :source_context_digest, :string
    add_column :payroll_razorpay_payouts, :validated_fund_account_id, :string
  end
end
