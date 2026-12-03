# frozen_string_literal: true

class CreatePayrollMercuryUsdPayouts < ActiveRecord::Migration[8.1]
  def change
    create_table :payroll_mercury_usd_payouts do |t|
      t.references :company, null: false, foreign_key: true
      t.references :payroll_run, null: false, foreign_key: true
      t.references :payroll_revision, null: false, foreign_key: true
      t.references :employment, null: false, foreign_key: true
      t.references :consultant_compensation, null: false, foreign_key: true
      t.references :prepared_by, null: false, foreign_key: { to_table: :users }
      t.references :submitted_by, foreign_key: { to_table: :users }
      t.integer :amount_minor, null: false
      t.string :currency, null: false, default: "USD"
      t.string :environment, null: false
      t.string :source_account_id, null: false
      t.string :mercury_recipient_id, null: false
      t.string :idempotency_key, null: false
      t.string :account_mask, null: false
      t.string :bank_details_digest, null: false
      t.string :recipient_digest, null: false
      t.string :line_digest, null: false
      t.string :payment_method, null: false, default: "ach"
      t.string :payout_status, null: false, default: "unsent"
      t.string :request_status
      t.string :provider_request_id
      t.string :transaction_status
      t.string :provider_transaction_id
      t.string :failure_reason
      t.datetime :submitted_at
      t.datetime :settled_at
      t.datetime :released_at
      t.timestamps
    end
    add_index :payroll_mercury_usd_payouts, :idempotency_key, unique: true
    add_index :payroll_mercury_usd_payouts, [:payroll_run_id, :employment_id], unique: true, where: "released_at IS NULL",
      name: "one_open_mercury_usd_payout"
    add_check_constraint :payroll_mercury_usd_payouts, <<~SQL.squish, name: "mercury_usd_payout_values"
      currency = 'USD' AND payment_method = 'ach' AND amount_minor > 0 AND amount_minor <= 1000000000
      AND environment IN ('live','sandbox') AND length(idempotency_key) BETWEEN 1 AND 128
      AND payout_status IN ('unsent','pending_approval','approved','rejected','cancelled','sent','failed','reversed')
    SQL
  end
end
