# frozen_string_literal: true

class AddOriginalDispatchPhaseToPayrollRazorpayPayouts < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      add_column :payroll_razorpay_payouts, :original_dispatch_phase, :string
      add_check_constraint :payroll_razorpay_payouts, <<~SQL.squish, name: "razorpay_original_dispatch_phase_valid"
        original_dispatch_phase IS NULL OR (
          submitted_at IS NOT NULL AND submitted_by_id IS NOT NULL AND dispatch_payload_digest IS NOT NULL AND (
            original_dispatch_phase = 'network_possible_v1' OR (
              original_dispatch_phase = 'pre_network_v1' AND payout_status = 'unsent' AND razorpay_payout_id IS NULL
            )
          )
        )
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE public.payroll_razorpay_payouts IN ACCESS EXCLUSIVE MODE NOWAIT"
      if connection.select_value("SELECT EXISTS (SELECT 1 FROM public.payroll_razorpay_payouts WHERE original_dispatch_phase IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve retained original Razorpay payout admission evidence"
      end

      remove_check_constraint :payroll_razorpay_payouts, name: "razorpay_original_dispatch_phase_valid"
      remove_column :payroll_razorpay_payouts, :original_dispatch_phase
    end
  end
end
