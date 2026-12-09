# frozen_string_literal: true

class ValidateRazorpayCreditConstraints < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "payroll_india_credit_razorpay_payout"
  INDEX_CONDITION = "payroll_razorpay_payout_id IS NOT NULL"

  def up
    index = connection.indexes(:payroll_india_credits).find { |candidate| candidate.name == INDEX_NAME }
    if index && !(index.unique && index.columns == ["payroll_razorpay_payout_id"] && index.where.to_s.delete("()") == INDEX_CONDITION)
      raise ActiveRecord::MigrationError, "Unexpected definition for the Razorpay payout credit index"
    end

    unless index&.valid?
      remove_index :payroll_india_credits, name: INDEX_NAME, algorithm: :concurrently if index
      add_index :payroll_india_credits, :payroll_razorpay_payout_id, unique: true,
        where: INDEX_CONDITION, algorithm: :concurrently, name: INDEX_NAME
    end
    validate_foreign_key :payroll_india_credits, :payroll_razorpay_payouts
    validate_check_constraint :payroll_india_credits, name: "payroll_india_credit_one_source"
  end

  def down
    connection.transaction do
      safety_assured do
        execute "LOCK TABLE payroll_india_credits IN ACCESS EXCLUSIVE MODE NOWAIT"
        if select_value("SELECT EXISTS (SELECT 1 FROM payroll_india_credits WHERE #{INDEX_CONDITION})")
          raise ActiveRecord::IrreversibleMigration, "Preserve uniqueness for recorded Razorpay payout credits"
        end

        remove_index :payroll_india_credits, name: INDEX_NAME
      end
    end
  end
end
