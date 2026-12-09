# frozen_string_literal: true

class EnableRazorpayConsultantInvoiceSource < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_index :payroll_consultant_invoices, :payroll_razorpay_payout_id, unique: true,
      where: "payroll_razorpay_payout_id IS NOT NULL", algorithm: :concurrently, name: "consultant_invoice_razorpay_payout"
    validate_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source"
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_consultant_invoices IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_consultant_invoices WHERE payroll_razorpay_payout_id IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve issued Razorpay consultant invoices"
      end

      add_check_constraint :payroll_consultant_invoices, <<~SQL.squish, name: "consultant_invoice_source", validate: false
        num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_mercury_usd_payout_id) = 1
        AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
        AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
          OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
      SQL
    end
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    remove_index :payroll_consultant_invoices, name: "consultant_invoice_razorpay_payout", algorithm: :concurrently
  end
end
