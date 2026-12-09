# frozen_string_literal: true

class RequireOneConsultantInvoiceSettlementWithAch < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id,payroll_india_handoff_id,payroll_mercury_usd_payout_id)=1
    AND number_digest ~ '^[0-9a-f]{64}$'
    AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode='generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode='existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL
  PREVIOUS_SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id,payroll_india_handoff_id)=1
    AND number_digest ~ '^[0-9a-f]{64}$'
    AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode='generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode='existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    add_foreign_key :payroll_consultant_invoices, :payroll_mercury_usd_payouts, validate: false
    validate_foreign_key :payroll_consultant_invoices, :payroll_mercury_usd_payouts
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    add_check_constraint :payroll_consultant_invoices, SOURCE_CHECK, name: "consultant_invoice_source", validate: false
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM payroll_consultant_invoices WHERE payroll_mercury_usd_payout_id IS NOT NULL)")
      raise ActiveRecord::IrreversibleMigration, "Consultant invoices already cite a Mercury ACH payout."
    end

    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    add_check_constraint :payroll_consultant_invoices, PREVIOUS_SOURCE_CHECK, name: "consultant_invoice_source", validate: false
    validate_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_source"
    remove_foreign_key :payroll_consultant_invoices, :payroll_mercury_usd_payouts
  end
end
