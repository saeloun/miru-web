# frozen_string_literal: true

class CreatePayrollRazorpayPayouts < ActiveRecord::Migration[8.1]
  def change
    create_table :payroll_razorpay_payouts do |t|
      t.references :company, null: false, foreign_key: true
      t.references :payroll_run, null: false, foreign_key: true
      t.references :payroll_revision, null: false, foreign_key: true
      t.references :employment, null: false, foreign_key: true
      t.references :consultant_compensation, null: false, foreign_key: true
      t.references :prepared_by, null: false, foreign_key: { to_table: :users }
      t.references :submitted_by, foreign_key: { to_table: :users }
      t.references :name_confirmed_by, foreign_key: { to_table: :users }
      t.bigint :amount_minor, null: false
      t.string :bank_details_digest, null: false
      t.string :account_mask, null: false
      t.string :idempotency_key, null: false
      t.string :validation_id
      t.string :validation_status, null: false, default: "pending"
      t.string :name_match, null: false, default: "pending"
      t.string :registered_name
      t.string :payout_status, null: false, default: "unsent"
      t.string :razorpay_payout_id
      t.string :failure_code
      t.datetime :validated_at
      t.datetime :name_confirmed_at
      t.datetime :submitted_at
      t.datetime :settled_at
      t.datetime :released_at
      t.timestamps
    end

    add_index :payroll_razorpay_payouts, :idempotency_key, unique: true
    add_index :payroll_razorpay_payouts, [:payroll_run_id, :employment_id], unique: true,
      where: "released_at IS NULL", name: "index_payroll_razorpay_payouts_one_open"
    add_check_constraint :payroll_razorpay_payouts, "amount_minor > 0", name: "payroll_razorpay_payout_amount"
    add_check_constraint :payroll_razorpay_payouts,
      "validation_status IN ('pending', 'active', 'invalid', 'failed')",
      name: "payroll_razorpay_payout_validation_status"
    add_check_constraint :payroll_razorpay_payouts,
      "name_match IN ('pending', 'matched', 'review')",
      name: "payroll_razorpay_payout_name_match"
    add_check_constraint :payroll_razorpay_payouts,
      "payout_status IN ('unsent', 'queued', 'pending', 'processing', 'processed', 'failed', 'reversed', 'cancelled')",
      name: "payroll_razorpay_payout_status"
  end
end
