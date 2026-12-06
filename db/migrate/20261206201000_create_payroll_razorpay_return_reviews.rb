# frozen_string_literal: true

class CreatePayrollRazorpayReturnReviews < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_return_reviews do |t|
      t.references :company, null: false, foreign_key: true
      t.references :payroll_razorpay_payout, null: false, foreign_key: true,
        index: { unique: true, name: "one_review_per_razorpay_return" }
      t.references :review_revision, null: false, foreign_key: { to_table: :payroll_revisions }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.bigint :amount_minor, null: false
      t.text :reason, null: false
      t.text :details, null: false
      t.datetime :created_at, null: false
      t.check_constraint "amount_minor > 0", name: "razorpay_return_review_amount_positive"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_return_review() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay return reviews are immutable';
          END IF;
          PERFORM payout.id
          FROM public.payroll_razorpay_payouts payout
          JOIN public.payroll_runs run ON run.id = payout.payroll_run_id AND run.company_id = payout.company_id
          WHERE payout.id = NEW.payroll_razorpay_payout_id AND payout.company_id = NEW.company_id
            AND payout.released_at IS NULL AND payout.payout_status = 'reversed'
            AND payout.submitted_at IS NOT NULL AND payout.razorpay_payout_id IS NOT NULL
            AND payout.source_context_digest IS NOT NULL AND payout.amount_minor = NEW.amount_minor
            AND run.accounts_reviewer_id = NEW.actor_id AND NEW.review_revision_id = (
              SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run.id ORDER BY number DESC LIMIT 1
            )
          FOR UPDATE OF payout;
          IF NOT FOUND OR (SELECT COALESCE(SUM(amount_minor), 0) FROM public.payroll_razorpay_bank_returns
            WHERE payroll_razorpay_payout_id = NEW.payroll_razorpay_payout_id AND company_id = NEW.company_id) <> NEW.amount_minor THEN
            RAISE EXCEPTION 'Razorpay return review requires the full returned payout and current Accounts reviewer';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_return_review_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_return_reviews
        FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_return_review();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_return_reviews IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_return_reviews)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay return reviews"
      end

      drop_table :payroll_razorpay_return_reviews
      execute "DROP FUNCTION public.protect_razorpay_return_review()"
    end
  end
end
