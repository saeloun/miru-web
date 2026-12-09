# frozen_string_literal: true

class AddDispatchPayloadDigestToPayrollRazorpayPayouts < ActiveRecord::Migration[8.1]
  def up
    add_column :payroll_razorpay_payouts, :dispatch_payload_digest, :string, limit: 64
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_razorpay_payouts IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_payouts WHERE dispatch_payload_digest IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve the recorded Razorpay payout dispatch evidence"
      end

      remove_column :payroll_razorpay_payouts, :dispatch_payload_digest
    end
  end
end
