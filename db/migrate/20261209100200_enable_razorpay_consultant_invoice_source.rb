# frozen_string_literal: true

class EnableRazorpayConsultantInvoiceSource < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Rollback restores the Mercury ACH settlement check. RazorpayX is no longer a source.
  MERCURY_SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_mercury_usd_payout_id) = 1
    AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    unless index_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id, name: "consultant_invoice_razorpay_payout")
      add_index :payroll_consultant_invoices, :payroll_razorpay_payout_id, unique: true,
        where: "payroll_razorpay_payout_id IS NOT NULL", algorithm: :concurrently,
        name: "consultant_invoice_razorpay_payout"
    end
    if foreign_key_exists?(:payroll_consultant_invoices, :payroll_razorpay_payouts)
      validate_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts
    end

    if check_constraint_exists?(:payroll_consultant_invoices, name: "consultant_invoice_payment_source")
      validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source"
      remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source" if check_constraint_exists?(:payroll_consultant_invoices, name: "consultant_invoice_source")
    elsif four_way_check?("consultant_invoice_source")
      safety_assured do
        execute <<~SQL.squish
          ALTER TABLE payroll_consultant_invoices
          RENAME CONSTRAINT consultant_invoice_source TO consultant_invoice_payment_source
        SQL
      end
    end
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_consultant_invoices IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_consultant_invoices WHERE payroll_razorpay_payout_id IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve issued Razorpay consultant invoices"
      end

      remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source", if_exists: true
      add_check_constraint :payroll_consultant_invoices, MERCURY_SOURCE_CHECK, name: "consultant_invoice_source", validate: false
    end
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    if index_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id, name: "consultant_invoice_razorpay_payout")
      remove_index :payroll_consultant_invoices, name: "consultant_invoice_razorpay_payout", algorithm: :concurrently
    end
  end

  private

    def four_way_check?(name)
      check = check_constraints(:payroll_consultant_invoices).find { |entry| entry.name == name }
      expression = check&.expression.to_s
      expression.include?("payroll_razorpay_payout_id") && expression.include?("payroll_mercury_usd_payout_id")
    end
end
