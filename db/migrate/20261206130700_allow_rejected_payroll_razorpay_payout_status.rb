# frozen_string_literal: true

class AllowRejectedPayrollRazorpayPayoutStatus < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LEGACY_STATUSES = %w[unsent queued pending processing processed failed reversed cancelled].freeze
  STATUS_CONSTRAINT = "payroll_razorpay_payout_status"
  REPLACEMENT_CONSTRAINT = "payroll_razorpay_payout_status_next"

  def up
    add_check_constraint :payroll_razorpay_payouts, status_check([*LEGACY_STATUSES, "rejected"]),
      name: REPLACEMENT_CONSTRAINT, validate: false, if_not_exists: true
    validate_check_constraint :payroll_razorpay_payouts, name: REPLACEMENT_CONSTRAINT

    connection.transaction do
      remove_check_constraint :payroll_razorpay_payouts, name: STATUS_CONSTRAINT
      safety_assured do
        execute "ALTER TABLE payroll_razorpay_payouts RENAME CONSTRAINT #{REPLACEMENT_CONSTRAINT} TO #{STATUS_CONSTRAINT}"
      end
    end
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_razorpay_payouts IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_payouts WHERE payout_status = 'rejected')")
        raise ActiveRecord::IrreversibleMigration, "Preserve rejected Razorpay payout history"
      end

      remove_check_constraint :payroll_razorpay_payouts, name: STATUS_CONSTRAINT
      add_check_constraint :payroll_razorpay_payouts, status_check(LEGACY_STATUSES), name: STATUS_CONSTRAINT, validate: false
      validate_check_constraint :payroll_razorpay_payouts, name: STATUS_CONSTRAINT
    end
  end

  private

    def status_check(statuses)
      "payout_status IN (#{statuses.map { |status| connection.quote(status) }.join(', ')})"
    end
end
