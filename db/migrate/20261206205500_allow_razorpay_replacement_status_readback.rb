# frozen_string_literal: true

class AllowRazorpayReplacementStatusReadback < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        DROP TRIGGER razorpay_replacement_dispatch_guard ON payroll_razorpay_replacement_dispatches;
        CREATE TRIGGER razorpay_replacement_dispatch_guard BEFORE INSERT OR DELETE ON payroll_razorpay_replacement_dispatches
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_dispatch();

        CREATE FUNCTION public.protect_razorpay_replacement_dispatch_status() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF to_jsonb(NEW) - ARRAY['status', 'provider_payout_id'] <> to_jsonb(OLD) - ARRAY['status', 'provider_payout_id']
            OR (OLD.provider_payout_id IS NOT NULL AND NEW.provider_payout_id IS DISTINCT FROM OLD.provider_payout_id)
          THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch claims cannot be changed';
          END IF;
          IF NOT (CASE OLD.status
            WHEN 'submission_unknown' THEN NEW.status IN ('pending', 'queued', 'processing', 'processed', 'failed', 'rejected', 'reversed', 'cancelled')
            WHEN 'pending' THEN NEW.status IN ('queued', 'processing', 'processed', 'failed', 'rejected', 'reversed', 'cancelled')
            WHEN 'queued' THEN NEW.status IN ('processing', 'processed', 'failed', 'rejected', 'reversed', 'cancelled')
            WHEN 'processing' THEN NEW.status IN ('processed', 'failed', 'reversed')
            WHEN 'processed' THEN NEW.status = 'reversed'
            WHEN 'failed' THEN NEW.status = 'reversed'
            ELSE FALSE
          END) THEN
            RAISE EXCEPTION 'Razorpay replacement dispatch status cannot move backwards or contradict a terminal outcome';
          END IF;
          RETURN NEW;
        END;
        $$;
        CREATE TRIGGER razorpay_replacement_dispatch_status_guard BEFORE UPDATE ON payroll_razorpay_replacement_dispatches
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_dispatch_status();
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP TRIGGER razorpay_replacement_dispatch_status_guard ON payroll_razorpay_replacement_dispatches;
        DROP FUNCTION public.protect_razorpay_replacement_dispatch_status();
        DROP TRIGGER razorpay_replacement_dispatch_guard ON payroll_razorpay_replacement_dispatches;
        CREATE TRIGGER razorpay_replacement_dispatch_guard BEFORE INSERT OR UPDATE OR DELETE ON payroll_razorpay_replacement_dispatches
          FOR EACH ROW EXECUTE FUNCTION public.protect_razorpay_replacement_dispatch();
      SQL
    end
  end
end
