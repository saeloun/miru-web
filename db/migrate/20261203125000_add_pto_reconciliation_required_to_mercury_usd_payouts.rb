# frozen_string_literal: true

class AddPtoReconciliationRequiredToMercuryUsdPayouts < ActiveRecord::Migration[8.1]
  def up
    add_column :payroll_mercury_usd_payouts, :pto_reconciliation_required, :boolean, default: false, null: false
    safety_assured do
      execute <<~SQL
        UPDATE payroll_mercury_usd_payouts payout
        SET pto_reconciliation_required = TRUE
        WHERE payout.released_at IS NULL AND EXISTS (
          SELECT 1 FROM payroll_pto_recoveries recovery
          WHERE recovery.company_id = payout.company_id AND recovery.payroll_run_id = payout.payroll_run_id
            AND recovery.employment_id = payout.employment_id
            AND ((payout.payout_status = 'sent' AND recovery.kind = 'reserved') OR
                 (payout.payout_status = 'reversed' AND recovery.kind = 'settled'))
            AND NOT EXISTS (SELECT 1 FROM payroll_pto_recoveries successor WHERE successor.previous_recovery_id = recovery.id)
        );
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_mercury_usd_payouts IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_mercury_usd_payouts WHERE pto_reconciliation_required)")
        raise ActiveRecord::IrreversibleMigration, "Resolve open ACH PTO reconciliation before removing this hold"
      end

      remove_column :payroll_mercury_usd_payouts, :pto_reconciliation_required, :boolean
    end
  end
end
