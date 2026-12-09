# frozen_string_literal: true

class EnableRazorpayConsultantInvoiceSource < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  PREVIOUS_SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id) = 1
    AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    unless index_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id, name: "consultant_invoice_razorpay_payout")
      add_index :payroll_consultant_invoices, :payroll_razorpay_payout_id, unique: true,
        where: "payroll_razorpay_payout_id IS NOT NULL", algorithm: :concurrently, name: "consultant_invoice_razorpay_payout"
    end
    validate_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts
    # Leave the Mercury settlement check in place. UnifyConsultantInvoiceSettlementSources
    # installs the single check that includes RazorpayX and Mercury ACH.
    return if column_exists?(:payroll_consultant_invoices, :payroll_mercury_usd_payout_id)

    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source"
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source" if check_constraint_exists?(:payroll_consultant_invoices, name: "consultant_invoice_source")
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_consultant_invoices IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_consultant_invoices WHERE payroll_razorpay_payout_id IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve issued Razorpay consultant invoices"
      end
      if column_exists?(:payroll_consultant_invoices, :payroll_mercury_usd_payout_id) &&
          select_value("SELECT EXISTS(SELECT 1 FROM payroll_consultant_invoices WHERE payroll_mercury_usd_payout_id IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve issued Mercury ACH consultant invoices"
      end

      remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source", if_exists: true
      add_check_constraint :payroll_consultant_invoices, PREVIOUS_SOURCE_CHECK, name: "consultant_invoice_source", validate: false
    end
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    if index_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id, name: "consultant_invoice_razorpay_payout")
      remove_index :payroll_consultant_invoices, name: "consultant_invoice_razorpay_payout", algorithm: :concurrently
    end
  end
end
