# frozen_string_literal: true

class AddRazorpaySourceToRemittanceDocuments < ActiveRecord::Migration[8.1]
  def up
    add_reference :payroll_remittance_documents, :payroll_razorpay_payout, index: false
    add_foreign_key :payroll_remittance_documents, :payroll_razorpay_payouts, validate: false
    change_column_null :payroll_remittance_documents, :payroll_payment_instruction_id, true
    add_check_constraint :payroll_remittance_documents, <<~SQL.squish, name: "remittance_document_payment_source", validate: false
      num_nonnulls(payroll_payment_instruction_id, payroll_razorpay_payout_id) = 1
        AND ((payroll_razorpay_payout_id IS NOT NULL AND document_kind = 'neft_credit_advice')
          OR (payroll_payment_instruction_id IS NOT NULL AND document_kind IN ('firc','fira','inward_remittance_advice')))
    SQL
    safety_assured do
      execute <<~SQL
        CREATE OR REPLACE FUNCTION validate_payroll_remittance_document() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM payroll_payment_instructions p WHERE p.id = NEW.payroll_payment_instruction_id AND p.company_id = NEW.company_id)
            AND NOT EXISTS (SELECT 1 FROM payroll_razorpay_payouts p WHERE p.id = NEW.payroll_razorpay_payout_id AND p.company_id = NEW.company_id) THEN
            RAISE EXCEPTION 'Remittance payment identity mismatch';
          END IF;
          IF NEW.previous_document_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM payroll_remittance_documents d WHERE d.id = NEW.previous_document_id AND d.company_id = NEW.company_id
            AND d.payroll_payment_instruction_id IS NOT DISTINCT FROM NEW.payroll_payment_instruction_id
            AND d.payroll_razorpay_payout_id IS NOT DISTINCT FROM NEW.payroll_razorpay_payout_id
            AND d.document_kind = NEW.document_kind
          ) THEN
            RAISE EXCEPTION 'Remittance correction identity mismatch';
          END IF;
          RETURN NEW;
        END; $$;
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        CREATE OR REPLACE FUNCTION validate_payroll_remittance_document() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM payroll_payment_instructions p WHERE p.id = NEW.payroll_payment_instruction_id AND p.company_id = NEW.company_id) THEN
            RAISE EXCEPTION 'Remittance payment identity mismatch';
          END IF;
          IF NEW.previous_document_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM payroll_remittance_documents d WHERE d.id = NEW.previous_document_id AND
            d.company_id = NEW.company_id AND d.payroll_payment_instruction_id = NEW.payroll_payment_instruction_id AND d.document_kind = NEW.document_kind
          ) THEN
            RAISE EXCEPTION 'Remittance correction identity mismatch';
          END IF;
          RETURN NEW;
        END; $$;
      SQL
      change_column_null :payroll_remittance_documents, :payroll_payment_instruction_id, false
      remove_check_constraint :payroll_remittance_documents, name: "remittance_document_payment_source"
      remove_reference :payroll_remittance_documents, :payroll_razorpay_payout, foreign_key: true, index: false
    end
  end
end
