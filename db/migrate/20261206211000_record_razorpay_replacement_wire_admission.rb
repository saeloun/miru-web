# frozen_string_literal: true

class RecordRazorpayReplacementWireAdmission < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute "LOCK TABLE public.payroll_razorpay_replacement_dispatches IN SHARE ROW EXCLUSIVE MODE"
      add_column :payroll_razorpay_replacement_dispatches, :wire_admission_enabled, :boolean, default: false, null: false
      create_table :payroll_razorpay_wire_admissions do |t|
        t.references :dispatch, null: false, index: false,
          foreign_key: { to_table: :payroll_razorpay_replacement_dispatches }
        t.references :approval, null: false, foreign_key: { to_table: :payroll_razorpay_replacement_approvals }
        t.datetime :admitted_at, null: false
        t.datetime :stopped_before_wire_at
      end
      add_index :payroll_razorpay_wire_admissions, :dispatch_id, unique: true, where: "stopped_before_wire_at IS NULL",
        name: "one_active_razorpay_wire_admission_per_dispatch"

      execute <<~SQL
        INSERT INTO public.payroll_razorpay_wire_admissions (dispatch_id, approval_id, admitted_at)
        SELECT dispatch.id, preparation.replacement_approval_id, dispatch.claimed_at
        FROM public.payroll_razorpay_replacement_dispatches dispatch
        JOIN public.payroll_razorpay_replacement_preparations preparation ON preparation.id = dispatch.preparation_id;

        CREATE FUNCTION public.protect_razorpay_wire_admission() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          run_id bigint;
        BEGIN
          IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'Razorpay wire admission records cannot be changed';
          END IF;
          IF TG_OP = 'UPDATE' AND (
            OLD.stopped_before_wire_at IS NOT NULL OR NEW.stopped_before_wire_at IS NULL
            OR NEW.stopped_before_wire_at < OLD.admitted_at
            OR to_jsonb(NEW) - 'stopped_before_wire_at' <> to_jsonb(OLD) - 'stopped_before_wire_at'
          ) THEN
            RAISE EXCEPTION 'Razorpay wire admission records cannot be changed';
          END IF;
          IF TG_OP = 'INSERT' AND NEW.stopped_before_wire_at IS NOT NULL THEN
            RAISE EXCEPTION 'Razorpay wire admission must start active';
          END IF;
          IF current_setting('transaction_isolation') <> 'read committed' THEN
            RAISE EXCEPTION 'Record Razorpay wire admission in a read committed transaction';
          END IF;
          SELECT payout.payroll_run_id INTO run_id
          FROM public.payroll_razorpay_replacement_dispatches dispatch
          JOIN public.payroll_razorpay_payouts payout ON payout.id = dispatch.original_payout_id
          WHERE dispatch.id = NEW.dispatch_id;
          PERFORM id FROM public.payroll_runs WHERE id = run_id FOR UPDATE;

          PERFORM dispatch.id
          FROM public.payroll_razorpay_replacement_dispatches dispatch
          JOIN public.payroll_razorpay_replacement_preparations preparation ON preparation.id = dispatch.preparation_id
          JOIN public.payroll_razorpay_replacement_approvals original_approval ON original_approval.id = preparation.replacement_approval_id
          JOIN public.payroll_razorpay_replacement_approvals latest_approval ON latest_approval.id = NEW.approval_id
          JOIN public.payroll_runs run ON run.id = run_id
          WHERE dispatch.id = NEW.dispatch_id AND dispatch.wire_admission_enabled AND dispatch.status = 'submission_unknown'
            AND dispatch.provider_payout_id IS NULL
            AND (
              TG_OP = 'UPDATE' OR (
                run.final_reviewer_id = dispatch.claimed_by_id AND latest_approval.company_id = run.company_id
                AND latest_approval.return_review_id = original_approval.return_review_id AND NEW.admitted_at >= dispatch.claimed_at
                AND latest_approval.payroll_revision_id = (
                  SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run_id ORDER BY number DESC LIMIT 1
                )
              )
            )
          FOR UPDATE OF dispatch;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay wire admission requires an unsent claim and current approval';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_wire_admission_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_wire_admissions
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_wire_admission();
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        LOCK TABLE public.payroll_razorpay_replacement_dispatches, public.payroll_razorpay_wire_admissions
          IN ACCESS EXCLUSIVE MODE NOWAIT
      SQL
      retained_wire_state = connection.select_value(<<~SQL)
        SELECT EXISTS (SELECT 1 FROM public.payroll_razorpay_wire_admissions)
          OR EXISTS (SELECT 1 FROM public.payroll_razorpay_replacement_dispatches WHERE wire_admission_enabled)
      SQL
      if retained_wire_state
        raise ActiveRecord::IrreversibleMigration, "Preserve retained Razorpay wire admission state"
      end

      drop_table :payroll_razorpay_wire_admissions
      execute "DROP FUNCTION public.protect_razorpay_wire_admission()"
      remove_column :payroll_razorpay_replacement_dispatches, :wire_admission_enabled
    end
  end
end
