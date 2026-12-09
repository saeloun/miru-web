# frozen_string_literal: true

class RecordMercuryAchDispatchPhase < ActiveRecord::Migration[8.1]
  def up
    add_column :payroll_mercury_usd_payouts, :dispatch_phase, :string
    add_column :payroll_mercury_usd_payouts, :dispatch_fingerprint, :string
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_mercury_usd_payouts IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_mercury_usd_payouts WHERE dispatch_phase IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve Mercury ACH dispatch phase evidence"
      end

      remove_columns :payroll_mercury_usd_payouts, :dispatch_phase, :dispatch_fingerprint, type: :string
    end
  end
end
