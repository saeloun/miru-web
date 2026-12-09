# frozen_string_literal: true

class AllowNewRazorpayPreparationsBeforeDispatch < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      lock_replacement_tables
      add_reference :payroll_razorpay_replacement_dispatches, :original_payout, index: false
      execute <<~SQL
        ALTER TABLE public.payroll_razorpay_replacement_dispatches DISABLE TRIGGER razorpay_replacement_dispatch_status_guard;
        UPDATE public.payroll_razorpay_replacement_dispatches dispatch
        SET original_payout_id = preparation.original_payout_id
        FROM public.payroll_razorpay_replacement_preparations preparation
        WHERE dispatch.preparation_id = preparation.id;
        ALTER TABLE public.payroll_razorpay_replacement_dispatches ENABLE TRIGGER razorpay_replacement_dispatch_status_guard;
      SQL
      change_column_null :payroll_razorpay_replacement_dispatches, :original_payout_id, false
      add_foreign_key :payroll_razorpay_replacement_dispatches, :payroll_razorpay_payouts, column: :original_payout_id
      add_index :payroll_razorpay_replacement_dispatches, :original_payout_id, unique: true, name: "one_razorpay_dispatch_per_original"
      add_index :payroll_razorpay_replacement_preparations, :original_payout_id, name: "index_razorpay_preparations_on_original"
      remove_index :payroll_razorpay_replacement_preparations, name: "one_razorpay_preparation_per_original"

      execute <<~SQL
        CREATE FUNCTION public.admit_razorpay_replacement_dispatch() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          target_original_id bigint;
          target_run_id bigint;
        BEGIN
          IF current_setting('transaction_isolation') <> 'read committed' THEN
            RAISE EXCEPTION 'Record Razorpay replacement dispatches in a read committed transaction';
          END IF;

          SELECT original.id, original.payroll_run_id INTO target_original_id, target_run_id
          FROM public.payroll_razorpay_replacement_preparations preparation
          JOIN public.payroll_razorpay_payouts original ON original.id = preparation.original_payout_id
          WHERE preparation.id = NEW.preparation_id;
          IF NOT FOUND OR (NEW.original_payout_id IS NOT NULL AND NEW.original_payout_id <> target_original_id) THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch must claim its prepared original payout';
          END IF;

          PERFORM run.id FROM public.payroll_runs run
          WHERE run.id = target_run_id AND run.final_reviewer_id = NEW.claimed_by_id
          FOR UPDATE;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch requires the assigned Owner';
          END IF;

          PERFORM original.id
          FROM public.payroll_razorpay_payouts original
          JOIN public.payroll_razorpay_replacement_preparations preparation ON preparation.original_payout_id = original.id
          JOIN public.payroll_razorpay_replacement_approvals approval ON approval.id = preparation.replacement_approval_id
          WHERE original.id = target_original_id AND preparation.id = NEW.preparation_id
            AND approval.payroll_revision_id = (
              SELECT id FROM public.payroll_revisions WHERE payroll_run_id = target_run_id ORDER BY number DESC LIMIT 1
            )
          FOR UPDATE OF original;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch requires a preparation for the current payroll revision';
          END IF;

          NEW.original_payout_id := target_original_id;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_dispatch_admission_guard BEFORE INSERT ON payroll_razorpay_replacement_dispatches
          FOR EACH ROW EXECUTE FUNCTION public.admit_razorpay_replacement_dispatch();

        CREATE FUNCTION public.require_unclaimed_razorpay_replacement() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF EXISTS (
            SELECT 1 FROM public.payroll_razorpay_replacement_dispatches WHERE original_payout_id = NEW.original_payout_id
          ) THEN
            RAISE EXCEPTION 'A Razorpay replacement dispatch is already recorded for this payout';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_preparation_unclaimed_guard BEFORE INSERT ON payroll_razorpay_replacement_preparations
          FOR EACH ROW EXECUTE FUNCTION public.require_unclaimed_razorpay_replacement();
      SQL
    end
  end

  def down
    safety_assured do
      lock_replacement_tables
      if select_value(<<~SQL)
        SELECT EXISTS (
          SELECT 1 FROM public.payroll_razorpay_replacement_preparations GROUP BY original_payout_id HAVING COUNT(*) > 1
        )
      SQL
        raise ActiveRecord::IrreversibleMigration, "Preserve retained Razorpay replacement preparations"
      end

      add_index :payroll_razorpay_replacement_preparations, :original_payout_id, unique: true, name: "one_razorpay_preparation_per_original"
      remove_index :payroll_razorpay_replacement_preparations, name: "index_razorpay_preparations_on_original"
      execute <<~SQL
        DROP TRIGGER razorpay_replacement_preparation_unclaimed_guard ON public.payroll_razorpay_replacement_preparations;
        DROP FUNCTION public.require_unclaimed_razorpay_replacement();
        DROP TRIGGER razorpay_replacement_dispatch_admission_guard ON public.payroll_razorpay_replacement_dispatches;
        DROP FUNCTION public.admit_razorpay_replacement_dispatch();
      SQL
      remove_column :payroll_razorpay_replacement_dispatches, :original_payout_id
    end
  end

  private

    def lock_replacement_tables
      execute <<~SQL
        LOCK TABLE public.payroll_razorpay_replacement_preparations, public.payroll_razorpay_replacement_dispatches
          IN ACCESS EXCLUSIVE MODE NOWAIT
      SQL
    end
end
