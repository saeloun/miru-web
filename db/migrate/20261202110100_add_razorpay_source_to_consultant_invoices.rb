# frozen_string_literal: true

class AddRazorpaySourceToConsultantInvoices < ActiveRecord::Migration[8.1]
  PAYMENT_SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_razorpay_payout_id) = 1
    AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    add_reference :payroll_consultant_invoices, :payroll_razorpay_payout, index: false
    add_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts, validate: false
    # Mercury ACH already owns consultant_invoice_source. The later unification
    # migration replaces that check with one that also allows RazorpayX.
    return if column_exists?(:payroll_consultant_invoices, :payroll_mercury_usd_payout_id)

    add_check_constraint :payroll_consultant_invoices, PAYMENT_SOURCE_CHECK, name: "consultant_invoice_payment_source", validate: false
  end

  def down
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source", if_exists: true
    if foreign_key_exists?(:payroll_consultant_invoices, :payroll_razorpay_payouts)
      remove_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts
    end
    return unless column_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id)

    safety_assured { remove_column :payroll_consultant_invoices, :payroll_razorpay_payout_id }
  end
end
