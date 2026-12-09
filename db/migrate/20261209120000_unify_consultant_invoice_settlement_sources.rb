# frozen_string_literal: true

class UnifyConsultantInvoiceSettlementSources < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Exactly one settlement source: Mercury wire group, India handoff, Mercury ACH, or RazorpayX.
  SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_mercury_usd_payout_id, payroll_razorpay_payout_id) = 1
    AND number_digest ~ '^[0-9a-f]{64}$'
    AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    # Develop's Razorpay migrations already install this rule as consultant_invoice_payment_source.
    # Keep that name. Older databases that unified under consultant_invoice_source are renamed.
    if four_way_check?("consultant_invoice_payment_source")
      validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source"
      remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source" if check_constraint_exists?(:payroll_consultant_invoices, name: "consultant_invoice_source")
      return
    end

    if four_way_check?("consultant_invoice_source")
      safety_assured do
        execute <<~SQL.squish
          ALTER TABLE payroll_consultant_invoices
          RENAME CONSTRAINT consultant_invoice_source TO consultant_invoice_payment_source
        SQL
      end
      return
    end

    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source", if_exists: true
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source", if_exists: true
    add_check_constraint :payroll_consultant_invoices, SOURCE_CHECK, name: "consultant_invoice_payment_source", validate: false
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Consultant invoice settlement sources stay unified across RazorpayX and Mercury ACH"
  end

  private

    def four_way_check?(name)
      check = check_constraints(:payroll_consultant_invoices).find { |entry| entry.name == name }
      expression = check&.expression.to_s
      expression.include?("payroll_razorpay_payout_id") && expression.include?("payroll_mercury_usd_payout_id")
    end
end
