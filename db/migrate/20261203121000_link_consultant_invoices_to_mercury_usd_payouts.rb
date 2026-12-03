# frozen_string_literal: true

class LinkConsultantInvoicesToMercuryUsdPayouts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :payroll_consultant_invoices, :payroll_mercury_usd_payout, index: { algorithm: :concurrently }, foreign_key: false
  end
end
