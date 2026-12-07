# frozen_string_literal: true

class CreatePayrollRazorpayRecoveryDocuments < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_recovery_documents do |t|
      t.references :company, null: false, foreign_key: true
      t.references :payroll_razorpay_payout, null: false, foreign_key: true
      t.references :payroll_revision, null: false, foreign_key: true
      t.references :reviewer, null: false, foreign_key: { to_table: :users }
      t.references :blob, null: false, foreign_key: { to_table: :active_storage_blobs }
      t.string :kind, null: false
      t.string :idempotency_key, null: false
      t.string :command_digest, null: false
      t.text :details, null: false
      t.datetime :created_at, null: false
      t.index [:company_id, :idempotency_key], unique: true, name: "razorpay_recovery_document_command"
      t.check_constraint "kind IN ('provider_receipt', 'bank_statement') AND length(idempotency_key) BETWEEN 1 AND 100 AND command_digest ~ '^[0-9a-f]{64}$'",
        name: "razorpay_recovery_document_values"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_recovery_document() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            RAISE EXCEPTION 'Razorpay recovery evidence is immutable';
          END IF;
          IF NOT EXISTS (
            SELECT 1 FROM public.payroll_razorpay_payouts payout
            JOIN public.payroll_runs run ON run.id = payout.payroll_run_id AND run.company_id = payout.company_id
            WHERE payout.id = NEW.payroll_razorpay_payout_id AND payout.company_id = NEW.company_id
              AND payout.payroll_revision_id = NEW.payroll_revision_id AND run.accounts_reviewer_id = NEW.reviewer_id
          ) THEN
            RAISE EXCEPTION 'Razorpay recovery evidence does not match the payout';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_recovery_document_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_recovery_documents
        FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_recovery_document();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_recovery_documents IN ACCESS EXCLUSIVE MODE"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_recovery_documents)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay recovery evidence"
      end

      drop_table :payroll_razorpay_recovery_documents
      execute "DROP FUNCTION public.protect_razorpay_recovery_document()"
    end
  end
end
