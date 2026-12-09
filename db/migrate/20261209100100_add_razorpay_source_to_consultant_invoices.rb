# frozen_string_literal: true

class AddRazorpaySourceToConsultantInvoices < ActiveRecord::Migration[8.1]
  def change
    add_reference :payroll_consultant_invoices, :payroll_razorpay_payout, index: false
    add_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts, validate: false
    add_check_constraint :payroll_consultant_invoices, <<~SQL.squish, name: "consultant_invoice_payment_source", validate: false
      num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_mercury_usd_payout_id, payroll_razorpay_payout_id) = 1
      AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
      AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
        OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
    SQL
  end
end
