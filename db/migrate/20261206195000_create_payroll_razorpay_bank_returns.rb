# frozen_string_literal: true

class CreatePayrollRazorpayBankReturns < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_bank_returns do |t|
      t.references :company, null: false, foreign_key: true
      t.references :payroll_razorpay_payout, null: false, foreign_key: true
      t.references :payroll_razorpay_recovery_document, null: false, foreign_key: true
      t.references :review_revision, null: false, foreign_key: { to_table: :payroll_revisions }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.bigint :amount_minor, null: false
      t.date :returned_on, null: false
      t.text :reference, null: false
      t.string :reference_digest, null: false
      t.datetime :created_at, null: false
      t.index [:company_id, :reference_digest], unique: true, name: "razorpay_bank_return_reference"
      t.check_constraint "amount_minor > 0 AND reference_digest ~ '^[0-9a-f]{64}$'", name: "razorpay_bank_return_values"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_bank_return() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          principal bigint;
          prior_returns numeric;
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay bank returns are immutable';
          END IF;
          IF current_setting('transaction_isolation') <> 'read committed' THEN
            RAISE EXCEPTION 'Record Razorpay bank returns in a read committed transaction';
          END IF;
          PERFORM 1
          FROM public.payroll_razorpay_payouts payout
          JOIN public.payroll_runs run ON run.id = payout.payroll_run_id AND run.company_id = payout.company_id
          WHERE payout.id = NEW.payroll_razorpay_payout_id AND payout.company_id = NEW.company_id
          FOR SHARE OF run;
          SELECT payout.amount_minor INTO principal
          FROM public.payroll_razorpay_payouts payout
          JOIN public.payroll_runs run ON run.id = payout.payroll_run_id AND run.company_id = payout.company_id
          JOIN public.payroll_razorpay_recovery_documents evidence ON evidence.id = NEW.payroll_razorpay_recovery_document_id
          WHERE payout.id = NEW.payroll_razorpay_payout_id AND payout.company_id = NEW.company_id
            AND payout.payout_status = 'reversed' AND payout.released_at IS NULL
            AND payout.submitted_at IS NOT NULL AND payout.razorpay_payout_id IS NOT NULL
            AND evidence.company_id = payout.company_id AND evidence.payroll_razorpay_payout_id = payout.id
            AND evidence.payroll_revision_id = payout.payroll_revision_id AND evidence.kind = 'bank_statement'
            AND run.accounts_reviewer_id = NEW.actor_id AND NEW.review_revision_id = (
              SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run.id ORDER BY number DESC LIMIT 1
            )
          FOR UPDATE OF payout;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay bank return does not match the payout and approved statement';
          END IF;
          SELECT COALESCE(SUM(amount_minor), 0) INTO prior_returns
          FROM public.payroll_razorpay_bank_returns WHERE payroll_razorpay_payout_id = NEW.payroll_razorpay_payout_id;
          IF prior_returns + NEW.amount_minor > principal THEN
            RAISE EXCEPTION 'Razorpay bank returns exceed the original payout principal';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_bank_return_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_bank_returns
        FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_bank_return();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_bank_returns IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_bank_returns)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay bank returns"
      end

      drop_table :payroll_razorpay_bank_returns
      execute "DROP FUNCTION public.protect_razorpay_bank_return()"
    end
  end
end
