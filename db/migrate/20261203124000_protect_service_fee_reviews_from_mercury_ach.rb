# frozen_string_literal: true

class ProtectServiceFeeReviewsFromMercuryAch < ActiveRecord::Migration[8.1]
  ORIGINAL_BANK_CHECK = "IF EXISTS(SELECT 1 FROM public.payroll_india_handoffs h JOIN public.payroll_runs r ON r.id=h.payroll_run_id"
  ACH_BANK_CHECK = <<~SQL.chomp.freeze
    IF EXISTS(SELECT 1 FROM public.payroll_mercury_usd_payouts p JOIN public.payroll_runs r ON r.id=p.payroll_run_id
          WHERE p.company_id=NEW.company_id AND r.company_id=NEW.company_id AND r.period>=NEW.period
          AND p.employment_id=NEW.employment_id AND p.released_at IS NULL) OR
          #{ORIGINAL_BANK_CHECK.delete_prefix("IF ")}
  SQL

  def up
    replace_bank_check(ORIGINAL_BANK_CHECK, ACH_BANK_CHECK)
  end

  def down
    replace_bank_check(ACH_BANK_CHECK, ORIGINAL_BANK_CHECK)
  end

  private

    def replace_bank_check(from, to)
      definition = select_value("SELECT pg_get_functiondef('public.validate_consultant_service_fee_review()'::regprocedure)")
      return if definition.scan(to).one?
      raise "Unexpected service fee review validation definition" unless definition.scan(from).one?

      safety_assured { execute definition.sub(from, to) }
    end
end
