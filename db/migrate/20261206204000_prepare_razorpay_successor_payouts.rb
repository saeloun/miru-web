# frozen_string_literal: true

class PrepareRazorpaySuccessorPayouts < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_replacement_preparations do |t|
      t.references :replacement_approval, null: false, foreign_key: { to_table: :payroll_razorpay_replacement_approvals },
        index: { unique: true, name: "one_razorpay_preparation_per_approval" }
      t.references :original_payout, null: false, foreign_key: { to_table: :payroll_razorpay_payouts },
        index: { unique: true, name: "one_razorpay_preparation_per_original" }
      t.references :prepared_by, null: false, foreign_key: { to_table: :users }
      t.uuid :reference, null: false
      t.datetime :created_at, null: false
      t.index :reference, unique: true, name: "index_razorpay_replacement_preparations_on_reference"
      t.check_constraint "reference::text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'",
        name: "razorpay_replacement_preparation_reference"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_replacement_preparation() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          target_run_id bigint;
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay replacement preparations are immutable';
          END IF;
          IF current_setting('transaction_isolation') <> 'read committed' THEN
            RAISE EXCEPTION 'Record Razorpay replacement preparations in a read committed transaction';
          END IF;

          SELECT run.id INTO target_run_id
          FROM public.payroll_razorpay_replacement_approvals approval
          JOIN public.payroll_razorpay_return_reviews review ON review.id = approval.return_review_id
          JOIN public.payroll_razorpay_payouts original ON original.id = review.payroll_razorpay_payout_id
          JOIN public.payroll_runs run ON run.id = original.payroll_run_id AND run.company_id = original.company_id
          WHERE approval.id = NEW.replacement_approval_id AND original.id = NEW.original_payout_id
            AND approval.company_id = run.company_id AND review.company_id = run.company_id
          FOR UPDATE OF run;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement preparation requires the current approval for its original payout';
          END IF;

          PERFORM original.id
          FROM public.payroll_razorpay_replacement_approvals approval
          JOIN public.payroll_razorpay_return_reviews review ON review.id = approval.return_review_id
          JOIN public.payroll_razorpay_payouts original ON original.id = review.payroll_razorpay_payout_id
          JOIN public.payroll_runs run ON run.id = original.payroll_run_id AND run.company_id = original.company_id
          JOIN public.payroll_revisions revision ON revision.id = approval.payroll_revision_id AND revision.payroll_run_id = run.id
          JOIN public.payroll_approvals accounts ON accounts.id = approval.accounts_approval_id AND accounts.payroll_revision_id = revision.id
          JOIN public.payroll_approvals final ON final.id = approval.final_approval_id AND final.payroll_revision_id = revision.id
          WHERE approval.id = NEW.replacement_approval_id AND original.id = NEW.original_payout_id
            AND run.id = target_run_id AND approval.company_id = run.company_id AND review.company_id = run.company_id
            AND run.currency = 'INR' AND original.released_at IS NULL AND original.payout_status = 'reversed'
            AND original.amount_minor = review.amount_minor AND original.submitted_at IS NOT NULL
            AND original.razorpay_payout_id ~ '^pout_[A-Za-z0-9]+$' AND original.validated_fund_account_id ~ '^fa_[A-Za-z0-9]+$'
            AND original.source_context_digest ~ '^[a-f0-9]{64}$'
            AND revision.id = (SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run.id ORDER BY number DESC LIMIT 1)
            AND accounts.stage = 'accounts' AND accounts.actor_id = run.accounts_reviewer_id
            AND final.stage = 'final' AND final.actor_id = run.final_reviewer_id AND final.actor_id = NEW.prepared_by_id
            AND final.actor_id <> accounts.actor_id
          FOR UPDATE OF original;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement preparation requires the current approval for its original payout';
          END IF;

          UPDATE public.payroll_razorpay_payouts SET released_at = released_at WHERE id = NEW.original_payout_id;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_preparation_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_replacement_preparations
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_preparation();

        CREATE FUNCTION public.hold_prepared_razorpay_original_payout() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF OLD.released_at IS NULL AND NEW.released_at IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.payroll_razorpay_replacement_preparations WHERE original_payout_id = OLD.id
          ) THEN
            RAISE EXCEPTION 'The original Razorpay payout remains held while its replacement is prepared';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_original_hold_guard BEFORE UPDATE OF released_at ON payroll_razorpay_payouts
          FOR EACH ROW EXECUTE FUNCTION public.hold_prepared_razorpay_original_payout();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_payouts, payroll_razorpay_replacement_preparations IN ACCESS EXCLUSIVE MODE NOWAIT"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_replacement_preparations)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay replacement preparations"
      end

      execute "DROP TRIGGER razorpay_replacement_original_hold_guard ON payroll_razorpay_payouts"
      execute "DROP FUNCTION public.hold_prepared_razorpay_original_payout()"
      drop_table :payroll_razorpay_replacement_preparations
      execute "DROP FUNCTION public.protect_razorpay_replacement_preparation()"
    end
  end
end
