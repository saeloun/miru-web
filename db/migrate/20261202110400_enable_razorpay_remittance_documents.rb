# frozen_string_literal: true

class EnableRazorpayRemittanceDocuments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_index :payroll_remittance_documents, [:payroll_razorpay_payout_id, :document_kind], unique: true,
      where: "previous_document_id IS NULL AND payroll_razorpay_payout_id IS NOT NULL",
      algorithm: :concurrently, name: "remittance_first_razorpay_document"
    validate_foreign_key :payroll_remittance_documents, :payroll_razorpay_payouts
    validate_check_constraint :payroll_remittance_documents, name: "remittance_document_payment_source"
    remove_check_constraint :payroll_remittance_documents, name: "remittance_document_kind"
  end

  def down
    connection.transaction do
      safety_assured { execute "LOCK TABLE payroll_remittance_documents IN ACCESS EXCLUSIVE MODE" }
      if select_value("SELECT EXISTS(SELECT 1 FROM payroll_remittance_documents WHERE payroll_razorpay_payout_id IS NOT NULL)")
        raise ActiveRecord::IrreversibleMigration, "Preserve Razorpay remittance evidence"
      end

      add_check_constraint :payroll_remittance_documents, "document_kind IN ('firc','fira','inward_remittance_advice')",
        name: "remittance_document_kind", validate: false
    end
    validate_check_constraint :payroll_remittance_documents, name: "remittance_document_kind"
    remove_index :payroll_remittance_documents, name: "remittance_first_razorpay_document", algorithm: :concurrently
  end
end
