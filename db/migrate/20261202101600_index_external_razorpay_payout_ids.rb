# frozen_string_literal: true

class IndexExternalRazorpayPayoutIds < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :payroll_razorpay_payouts, :razorpay_payout_id, unique: true, algorithm: :concurrently,
      where: "razorpay_payout_id IS NOT NULL", name: "index_payroll_razorpay_payouts_on_provider_payout"
  end
end
