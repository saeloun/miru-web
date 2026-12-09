# frozen_string_literal: true

class CreatePayrollContractorPayments < ActiveRecord::Migration[8.1]
  def change
    create_table :payroll_contractor_payments do |t|
      t.references :company, null: false, foreign_key: true
      t.references :employment, null: false, foreign_key: true
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.bigint :provider_payment_id
      t.bigint :amount_minor, null: false
      t.bigint :tax_minor, null: false, default: 0
      t.string :purpose, null: false
      t.date :execute_on, null: false
      t.string :remarks
      t.string :reference_token, null: false
      t.string :status, null: false, default: "unknown"
      t.string :failure_message
      t.datetime :paid_at
      t.datetime :deleted_at
      t.timestamps
    end

    add_index :payroll_contractor_payments, :reference_token, unique: true
    add_index :payroll_contractor_payments, :provider_payment_id, unique: true,
      where: "provider_payment_id IS NOT NULL", name: "index_payroll_contractor_payments_on_provider_payment"
    add_index :payroll_contractor_payments, :employment_id, unique: true, where: "status = 'unknown'",
      name: "index_payroll_contractor_payments_one_unknown"
    add_check_constraint :payroll_contractor_payments, "amount_minor > 0", name: "payroll_contractor_payment_amount"
    add_check_constraint :payroll_contractor_payments, "tax_minor >= 0", name: "payroll_contractor_payment_tax"
    add_check_constraint :payroll_contractor_payments,
      "status IN ('unknown', 'rejected', 'pending', 'paid', 'deleted')",
      name: "payroll_contractor_payment_status"
    add_check_constraint :payroll_contractor_payments,
      "purpose IN ('professional-services', 'technical-services', 'commission', 'interest', 'contractor-ind', 'contractor-other', 'rent-land', 'rent-plan', 'reimb-no-tds')",
      name: "payroll_contractor_payment_purpose"
    add_check_constraint :payroll_contractor_payments, "char_length(reference_token) BETWEEN 1 AND 64",
      name: "payroll_contractor_payment_reference"
    add_check_constraint :payroll_contractor_payments, "remarks IS NULL OR char_length(remarks) <= 500",
      name: "payroll_contractor_payment_remarks"
    add_check_constraint :payroll_contractor_payments, "failure_message IS NULL OR char_length(failure_message) <= 300",
      name: "payroll_contractor_payment_failure"
  end
end
