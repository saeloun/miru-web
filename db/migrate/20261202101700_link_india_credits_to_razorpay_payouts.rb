# frozen_string_literal: true

class LinkIndiaCreditsToRazorpayPayouts < ActiveRecord::Migration[8.1]
  def up
    add_reference :payroll_india_credits, :payroll_razorpay_payout, index: false
    add_foreign_key :payroll_india_credits, :payroll_razorpay_payouts, validate: false
    change_column_null :payroll_india_credits, :payroll_india_handoff_id, true
    add_check_constraint :payroll_india_credits,
      "num_nonnulls(payroll_india_handoff_id, payroll_razorpay_payout_id) = 1", name: "payroll_india_credit_one_source", validate: false
    add_column :payroll_razorpay_payouts, :credit_settled_at, :datetime
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_razorpay_payouts, payroll_india_credits IN ACCESS EXCLUSIVE MODE" }
      credit_evidence_exists = select_value(<<~SQL)
        SELECT EXISTS (SELECT 1 FROM payroll_india_credits WHERE payroll_razorpay_payout_id IS NOT NULL)
          OR EXISTS (SELECT 1 FROM payroll_razorpay_payouts WHERE credit_settled_at IS NOT NULL)
      SQL
      if credit_evidence_exists
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay credit and settlement evidence"
      end

      remove_column :payroll_razorpay_payouts, :credit_settled_at
      remove_check_constraint :payroll_india_credits, name: "payroll_india_credit_one_source"
      change_column_null :payroll_india_credits, :payroll_india_handoff_id, false
      remove_foreign_key :payroll_india_credits, :payroll_razorpay_payouts
      remove_reference :payroll_india_credits, :payroll_razorpay_payout, index: false
    end
  end
end
