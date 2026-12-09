# frozen_string_literal: true

class CreatePayrollRazorpayReplacementDispatches < ActiveRecord::Migration[8.1]
  def up
    create_table :payroll_razorpay_replacement_dispatches do |t|
      t.references :preparation, null: false, foreign_key: { to_table: :payroll_razorpay_replacement_preparations },
        index: { unique: true, name: "one_razorpay_dispatch_per_preparation" }
      t.references :claimed_by, null: false, foreign_key: { to_table: :users }
      t.bigint :amount_minor, null: false
      t.string :source_context_digest, limit: 64, null: false
      t.string :fund_account_id, null: false
      t.string :payload_digest, limit: 64, null: false
      t.datetime :claimed_at, null: false
      t.string :status, null: false, default: "submission_unknown"
      t.string :provider_payout_id
      t.index :provider_payout_id, unique: true, where: "provider_payout_id IS NOT NULL",
        name: "index_razorpay_replacement_dispatches_on_provider_payout"
      t.check_constraint "amount_minor >= 100 AND source_context_digest ~ '^[a-f0-9]{64}$' AND payload_digest ~ '^[a-f0-9]{64}$' AND fund_account_id ~ '^fa_[A-Za-z0-9]+$'",
        name: "razorpay_replacement_dispatch_claim"
      t.check_constraint "(status = 'submission_unknown' AND provider_payout_id IS NULL) OR (status IN ('queued', 'pending', 'processing', 'processed', 'failed', 'rejected', 'reversed', 'cancelled') AND provider_payout_id IS NOT NULL AND provider_payout_id ~ '^pout_[A-Za-z0-9]+$')",
        name: "razorpay_replacement_dispatch_outcome"
    end

    safety_assured do
      execute <<~SQL
        CREATE FUNCTION public.protect_razorpay_replacement_dispatch() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF TG_OP = 'INSERT' THEN
            IF NEW.status <> 'submission_unknown' OR NOT EXISTS (
              SELECT 1 FROM public.payroll_razorpay_replacement_preparations preparation
              JOIN public.payroll_razorpay_payouts original ON original.id = preparation.original_payout_id
              WHERE preparation.id = NEW.preparation_id AND preparation.prepared_by_id = NEW.claimed_by_id
                AND original.released_at IS NULL AND original.payout_status = 'reversed'
                AND original.amount_minor = NEW.amount_minor AND original.source_context_digest = NEW.source_context_digest
                AND original.validated_fund_account_id = NEW.fund_account_id
            ) THEN
              RAISE EXCEPTION 'Razorpay replacement dispatch must claim its prepared payout';
            END IF;
            RETURN NEW;
          END IF;
          IF TG_OP = 'DELETE' THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch claims are retained';
          END IF;
          IF OLD.status <> 'submission_unknown' OR NEW.status = 'submission_unknown' OR
            to_jsonb(NEW) - ARRAY['status', 'provider_payout_id'] <> to_jsonb(OLD) - ARRAY['status', 'provider_payout_id'] THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch claims cannot be changed';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_dispatch_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_replacement_dispatches
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_dispatch();
      SQL
    end
  end

  def down
    safety_assured do
      execute "LOCK TABLE payroll_razorpay_replacement_dispatches IN ACCESS EXCLUSIVE MODE NOWAIT"
      if select_value("SELECT EXISTS (SELECT 1 FROM payroll_razorpay_replacement_dispatches)")
        raise ActiveRecord::IrreversibleMigration, "Preserve recorded Razorpay replacement dispatches"
      end

      drop_table :payroll_razorpay_replacement_dispatches
      execute "DROP FUNCTION public.protect_razorpay_replacement_dispatch()"
    end
  end
end
