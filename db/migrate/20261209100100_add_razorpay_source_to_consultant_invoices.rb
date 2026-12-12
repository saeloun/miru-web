# frozen_string_literal: true

class AddRazorpaySourceToConsultantInvoices < ActiveRecord::Migration[8.1]
  # Four settlement sources: Mercury wire group, India handoff, Mercury ACH, or RazorpayX.
  # Added unvalidated. 20261209100200 validates it after the column is in place.
  PAYMENT_SOURCE_CHECK = <<~SQL.squish
    num_nonnulls(payroll_payment_group_id, payroll_india_handoff_id, payroll_mercury_usd_payout_id, payroll_razorpay_payout_id) = 1
    AND number_digest ~ '^[0-9a-f]{64}$' AND financial_year ~ '^[0-9]{4}-[0-9]{4}$'
    AND ((mode = 'generate' AND authorization_id IS NOT NULL AND original_blob_id IS NULL)
      OR (mode = 'existing' AND authorization_id IS NULL AND original_blob_id IS NOT NULL))
  SQL

  def up
    unless column_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id)
      add_reference :payroll_consultant_invoices, :payroll_razorpay_payout, index: false
    end
    unless foreign_key_exists?(:payroll_consultant_invoices, :payroll_razorpay_payouts)
      add_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts, validate: false
    end
    # A database that already unified on consultant_invoice_source keeps that check.
    # The following migration renames it to consultant_invoice_payment_source.
    return if check_constraint_exists?(:payroll_consultant_invoices, name: "consultant_invoice_payment_source")
    return if four_way_check?("consultant_invoice_source")

    add_check_constraint :payroll_consultant_invoices, PAYMENT_SOURCE_CHECK,
      name: "consultant_invoice_payment_source", validate: false
  end

  def down
    remove_check_constraint :payroll_consultant_invoices, name: "consultant_invoice_payment_source", if_exists: true
    if foreign_key_exists?(:payroll_consultant_invoices, :payroll_razorpay_payouts)
      remove_foreign_key :payroll_consultant_invoices, :payroll_razorpay_payouts
    end
    return unless column_exists?(:payroll_consultant_invoices, :payroll_razorpay_payout_id)

    safety_assured { remove_column :payroll_consultant_invoices, :payroll_razorpay_payout_id }
  end

  private

    def four_way_check?(name)
      check = check_constraints(:payroll_consultant_invoices).find { |entry| entry.name == name }
      expression = check&.expression.to_s
      expression.include?("payroll_razorpay_payout_id") && expression.include?("payroll_mercury_usd_payout_id")
    end
end
