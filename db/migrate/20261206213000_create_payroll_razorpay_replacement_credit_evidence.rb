# frozen_string_literal: true

class CreatePayrollRazorpayReplacementCreditEvidence < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_replacement_credit_evidence do |t|
      t.references :company, null: false, foreign_key: true
      t.references :dispatch, null: false, foreign_key: { to_table: :payroll_razorpay_replacement_dispatches },
        index: { unique: true, name: "one_razorpay_credit_evidence_per_dispatch" }
      t.references :wire_admission, null: false, foreign_key: { to_table: :payroll_razorpay_wire_admissions }
      t.references :original_credit, null: false, foreign_key: { to_table: :payroll_india_credits }
      t.references :capture_revision, null: false, foreign_key: { to_table: :payroll_revisions }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.references :receipt_blob, null: false, foreign_key: { to_table: :active_storage_blobs },
        index: { unique: true, name: "one_razorpay_credit_evidence_per_receipt" }
      t.string :environment, null: false, default: "test"
      t.string :provider_payout_id, null: false
      t.bigint :amount_minor, null: false
      t.date :credited_on, null: false
      t.text :reference, null: false
      t.string :reference_digest, limit: 64, null: false
      t.jsonb :receipt_descriptor, null: false
      t.datetime :observed_at, null: false
      t.datetime :created_at, null: false
      t.index [:company_id, :reference_digest], unique: true, name: "razorpay_credit_evidence_reference"
      t.check_constraint "environment = 'test' AND amount_minor >= 100 AND reference_digest ~ '^[a-f0-9]{64}$' AND provider_payout_id ~ '^pout_[A-Za-z0-9]+$'",
        name: "razorpay_credit_evidence_test_values"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_replacement_credit_evidence() RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
          target_run_id bigint;
          target_original_id bigint;
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay replacement credit evidence is immutable';
          END IF;
          IF current_setting('transaction_isolation') <> 'read committed' THEN
            RAISE EXCEPTION 'Record Razorpay replacement credit evidence in a read committed transaction';
          END IF;

          SELECT original.payroll_run_id, original.id INTO target_run_id, target_original_id
          FROM public.payroll_razorpay_replacement_dispatches dispatch
          JOIN public.payroll_razorpay_payouts original ON original.id = dispatch.original_payout_id
          WHERE dispatch.id = NEW.dispatch_id;

          PERFORM id FROM public.payroll_runs WHERE id = target_run_id FOR UPDATE;
          PERFORM id FROM public.payroll_razorpay_payouts WHERE id = target_original_id FOR UPDATE;

          PERFORM dispatch.id
          FROM public.payroll_razorpay_replacement_dispatches dispatch
          JOIN public.payroll_razorpay_replacement_preparations preparation ON preparation.id = dispatch.preparation_id
          JOIN public.payroll_razorpay_replacement_approvals prepared_approval ON prepared_approval.id = preparation.replacement_approval_id
          JOIN public.payroll_razorpay_wire_admissions admission ON admission.id = NEW.wire_admission_id AND admission.dispatch_id = dispatch.id
          JOIN public.payroll_razorpay_replacement_approvals approval ON approval.id = admission.approval_id
          JOIN public.payroll_razorpay_return_reviews review ON review.id = approval.return_review_id
          JOIN public.payroll_razorpay_payouts original ON original.id = dispatch.original_payout_id
          JOIN public.payroll_india_credits credit ON credit.id = NEW.original_credit_id AND credit.payroll_razorpay_payout_id = original.id
          JOIN public.payroll_runs run ON run.id = target_run_id
          WHERE dispatch.id = NEW.dispatch_id AND dispatch.wire_admission_enabled AND dispatch.status = 'processed'
            AND dispatch.provider_payout_id = NEW.provider_payout_id AND dispatch.amount_minor = NEW.amount_minor
            AND dispatch.source_context_digest = original.source_context_digest
            AND dispatch.fund_account_id = original.validated_fund_account_id
            AND admission.stopped_before_wire_at IS NULL AND admission.admitted_at <= NEW.observed_at
            AND preparation.original_payout_id = original.id AND original.id = target_original_id
            AND original.payout_status = 'reversed' AND original.released_at IS NULL AND original.credit_settled_at IS NOT NULL
            AND original.amount_minor = NEW.amount_minor AND credit.amount_minor = NEW.amount_minor AND credit.reference_digest <> NEW.reference_digest
            AND review.payroll_razorpay_payout_id = original.id AND review.amount_minor = NEW.amount_minor
            AND approval.return_review_id = prepared_approval.return_review_id
            AND run.currency = 'INR' AND run.accounts_reviewer_id = NEW.actor_id
            AND run.company_id = NEW.company_id AND original.company_id = NEW.company_id AND credit.company_id = NEW.company_id
            AND approval.company_id = NEW.company_id AND review.company_id = NEW.company_id
            AND NEW.capture_revision_id = (
              SELECT id FROM public.payroll_revisions WHERE payroll_run_id = run.id ORDER BY number DESC LIMIT 1
            )
          FOR UPDATE OF dispatch, admission;

          IF NOT FOUND THEN
            RAISE EXCEPTION 'Razorpay replacement credit evidence requires the admitted payout and its retained original credit';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_credit_evidence_guard
          BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_replacement_credit_evidence
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_credit_evidence();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE public.payroll_razorpay_replacement_credit_evidence IN ACCESS EXCLUSIVE MODE NOWAIT"
      if select_value("SELECT EXISTS (SELECT 1 FROM public.payroll_razorpay_replacement_credit_evidence)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay replacement credit evidence"
      end

      drop_table :payroll_razorpay_replacement_credit_evidence
      execute "DROP FUNCTION public.protect_razorpay_replacement_credit_evidence()"
    end
  end
end
