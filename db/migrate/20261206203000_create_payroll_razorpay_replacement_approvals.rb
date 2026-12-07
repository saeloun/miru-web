# frozen_string_literal: true

class CreatePayrollRazorpayReplacementApprovals < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_replacement_approvals do |t|
      t.references :company, null: false, foreign_key: true
      t.references :return_review, null: false, index: false, foreign_key: { to_table: :payroll_razorpay_return_reviews }
      t.references :payroll_revision, null: false, foreign_key: true
      t.references :accounts_approval, null: false, foreign_key: { to_table: :payroll_approvals }
      t.references :final_approval, null: false, foreign_key: { to_table: :payroll_approvals }
      t.datetime :created_at, null: false
      t.index [:return_review_id, :payroll_revision_id], unique: true, name: "one_razorpay_replacement_approval_per_revision"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_replacement_approval() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          target_run_id bigint;
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay replacement approvals are immutable';
          END IF;
          SELECT payout.payroll_run_id INTO target_run_id
          FROM public.payroll_razorpay_return_reviews review
          JOIN public.payroll_razorpay_payouts payout ON payout.id = review.payroll_razorpay_payout_id
          WHERE review.id = NEW.return_review_id AND review.company_id = NEW.company_id AND payout.company_id = NEW.company_id;
          PERFORM id FROM public.payroll_runs WHERE id = target_run_id AND company_id = NEW.company_id FOR UPDATE;
          PERFORM payout.id
          FROM public.payroll_razorpay_return_reviews review
          JOIN public.payroll_razorpay_payouts payout ON payout.id = review.payroll_razorpay_payout_id
          JOIN public.payroll_runs run ON run.id = payout.payroll_run_id AND run.company_id = payout.company_id
          JOIN public.payroll_revisions reviewed ON reviewed.id = review.review_revision_id AND reviewed.payroll_run_id = run.id
          JOIN public.payroll_revisions original ON original.id = payout.payroll_revision_id AND original.payroll_run_id = run.id
          JOIN public.payroll_revisions revision ON revision.id = NEW.payroll_revision_id AND revision.payroll_run_id = run.id
          JOIN public.payroll_approvals accounts ON accounts.id = NEW.accounts_approval_id AND accounts.payroll_revision_id = revision.id
          JOIN public.payroll_approvals final ON final.id = NEW.final_approval_id AND final.payroll_revision_id = revision.id
          CROSS JOIN LATERAL jsonb_array_elements(original.payroll_payload->'lines') AS retained(line)
          CROSS JOIN LATERAL jsonb_array_elements(revision.payroll_payload->'lines') AS replacement(line)
          WHERE review.id = NEW.return_review_id AND review.company_id = NEW.company_id AND run.id = target_run_id
            AND run.currency = 'INR' AND payout.released_at IS NULL AND payout.payout_status = 'reversed'
            AND payout.amount_minor = review.amount_minor AND payout.submitted_at IS NOT NULL
            AND payout.razorpay_payout_id IS NOT NULL AND payout.source_context_digest IS NOT NULL
            AND revision.number > reviewed.number AND reviewed.number >= original.number
            AND revision.id = (SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run.id ORDER BY number DESC LIMIT 1)
            AND accounts.stage = 'accounts' AND accounts.actor_id = run.accounts_reviewer_id
            AND final.stage = 'final' AND final.actor_id = run.final_reviewer_id AND final.actor_id <> accounts.actor_id
            AND retained.line->'employment_id' = to_jsonb(payout.employment_id)
            AND replacement.line->'employment_id' = retained.line->'employment_id'
            AND retained.line->>'pay_type' = 'consultant' AND retained.line->>'currency' = 'INR'
            AND retained.line #> '{amounts,net_minor}' = to_jsonb(payout.amount_minor)
            AND ((replacement.line - 'preparation') #- '{source_snapshot,captured_at}') =
              ((retained.line - 'preparation') #- '{source_snapshot,captured_at}')
            AND (COALESCE(replacement.line->'preparation', '{}'::jsonb) - 'billing_identity') =
              (COALESCE(retained.line->'preparation', '{}'::jsonb) - 'billing_identity')
          FOR UPDATE OF payout;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement approval requires the current successor revision and its assigned approvals';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_approval_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_replacement_approvals
        FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_approval();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_replacement_approvals IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_replacement_approvals)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay replacement approvals"
      end

      drop_table :payroll_razorpay_replacement_approvals
      execute "DROP FUNCTION public.protect_razorpay_replacement_approval()"
    end
  end
end
