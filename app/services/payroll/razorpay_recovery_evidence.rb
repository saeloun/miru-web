# frozen_string_literal: true

class Payroll::RazorpayRecoveryEvidence
  def initialize(run)
    @run = run
  end

  def record!(actor:, payout_id:, expected_digest:, kind:, reference:, idempotency_key:, file:)
    authorize!(actor)
    payout = find_payout(payout_id)
    validate_input!(kind, reference, idempotency_key, expected_digest)
    descriptor = Payroll::BillingEvidence.file_descriptor(file)
    reference = reference.strip
    command = Payroll::ConsultantInvoicePreparation.digest([payout.id, actor.id, expected_digest, kind, reference, descriptor])

    identity = locked(actor, payout) do
      existing = replay(idempotency_key, command)
      return existing if existing

      capture_identity!(payout, expected_digest)
    end

    blob = upload!(file, descriptor)
    locked(actor, payout) do
      replay(idempotency_key, command) || begin
        unless capture_identity!(payout, expected_digest) == identity
          raise Payroll::Workflow::Conflict, "Payout changed while evidence was uploaded"
        end

        documents.create!(payroll_razorpay_payout: payout, payroll_revision: payout.payroll_revision,
          reviewer: actor, blob:, kind:, idempotency_key:, command_digest: command,
          details: { "reference" => reference, "payout" => identity, "file" => descriptor.merge("checksum" => blob.checksum) })
      end
    end
  rescue ActiveRecord::RecordNotUnique
    raise Payroll::Workflow::Conflict, "This recovery evidence command is already in use", cause: nil
  ensure
    cleanup(blob)
  end

  def read!(actor:, payout_id:, document_id:)
    authorize!(actor)
    payout = find_payout(payout_id)
    document = documents.where(payroll_razorpay_payout: payout).find(document_id)
    bytes, type = Payroll::BillingEvidence.read_file!(document.blob, document.details.fetch("file"))
    authorize!(actor)
    [bytes, type]
  end

  def list(actor:, payout_id:)
    authorize!(actor)
    payout = find_payout(payout_id)
    records = documents.where(payroll_razorpay_payout: payout).order(id: :desc).pluck(:id, :kind)
    {
      can_record: recordable?(payout),
      recovery_documents: records.map { |id, kind| { id: id.to_s, kind: } }
    }
  end

  private

    def authorize!(actor)
      Payroll::Entitlement.require!(@run.company_id)
      return if actor && @run.eligible_actor?(actor, "accounts") &&
        User.kept.exists?(id: actor.id, current_workspace_id: @run.company_id) &&
        PayrollRun.exists?(id: @run.id, company_id: @run.company_id, accounts_reviewer_id: actor.id)

      raise Payroll::Workflow::NotAuthorized, "The assigned active accounts reviewer in this workspace is required"
    end

    def find_payout(id)
      PayrollRazorpayPayout.where(company_id: @run.company_id, payroll_run_id: @run.id).find(id)
    end

    def locked(actor, payout)
      @run.with_lock do
        payout.lock!
        authorize!(actor)
        yield
      end
    end

    def documents
      PayrollRazorpayRecoveryDocument.where(company_id: @run.company_id)
    end

    def capture_identity!(payout, expected_digest)
      unless @run.current_revision&.digest == expected_digest && expected_digest.present?
        raise Payroll::Workflow::Conflict, "Payroll revision changed before recovery evidence was recorded"
      end
      unless recordable?(payout)
        raise Payroll::Workflow::Conflict, "Recovery evidence requires a held payout with its original approved source"
      end

      payout.slice("payroll_run_id", "employment_id", "amount_minor", "bank_details_digest", "source_context_digest",
        "razorpay_payout_id", "validated_fund_account_id", "dispatch_payload_digest", "payout_status")
        .merge("submitted_at" => payout.submitted_at&.iso8601(6), "provider_reference" => payout.provider_reference,
          "settled_at" => payout.settled_at&.iso8601(6), "credit_settled_at" => payout.credit_settled_at&.iso8601(6), "bank_credit_id" => payout.bank_credit&.id,
          "original_revision_digest" => payout.payroll_revision.digest, "original_line_digest" => approved_line_digest!(payout),
          "capture_revision_digest" => expected_digest)
    end

    def recordable?(payout)
      payout.released_at.nil? && (payout.submission_unknown? || payout.payout_status.in?(%w[failed reversed])) &&
        payout.source_context_digest.present?
    end

    def approved_line_digest!(payout)
      revision = payout.payroll_revision
      line = revision.payroll_payload.fetch("lines").find { |entry| entry["employment_id"] == payout.employment_id }
      unless Payroll::ConsultantInvoiceIssue.revision_intact?(@run, revision) && @run.currency == "INR" &&
          line && line["pay_type"] == "consultant" && line["currency"] == "INR" && line.dig("amounts", "net_minor") == payout.amount_minor
        raise Payroll::Workflow::Conflict, "Recovery evidence does not match the original approved payout line"
      end

      Payroll::IndiaHandoff.line_digest(line)
    end

    def replay(key, command)
      existing = documents.find_by(idempotency_key: key)
      if existing && existing.command_digest != command
        raise Payroll::Workflow::Conflict, "This recovery evidence command changed"
      end

      existing
    end

    def validate_input!(kind, reference, key, expected_digest)
      unless PayrollRazorpayRecoveryDocument::KINDS.include?(kind) && reference.is_a?(String) &&
          reference.valid_encoding? && reference.strip.length.between?(1, 200) && !reference.match?(/[[:cntrl:]]/) &&
          key.is_a?(String) && key.valid_encoding? && key.match?(/\A[A-Za-z0-9_-]{1,100}\z/) &&
          expected_digest.is_a?(String) && expected_digest.valid_encoding? && expected_digest.match?(/\A[0-9a-f]{64}\z/)
        raise Payroll::ConsultantReview::InvalidInput, "Choose an evidence type, reference, and upload identity"
      end
    end

    def upload!(file, descriptor)
      file.tempfile.rewind
      type = descriptor.fetch("content_type")
      blob = ActiveStorage::Blob.build_after_unfurling(io: file.tempfile, filename: "recovery-evidence.#{Payroll::BillingEvidence::TYPES.fetch(type)}",
        content_type: type, identify: false)
      raise Payroll::Workflow::Conflict, "Private recovery evidence storage is required" if blob.service.public?

      blob.save!
      ActiveStorage::Blob.current_transaction.after_rollback { remove_rolled_back_file(blob) }
      file.tempfile.rewind
      blob.upload_without_unfurling(file.tempfile)
      Payroll::BillingEvidence.read_file!(blob, descriptor.merge("checksum" => blob.checksum))
      blob
    rescue StandardError
      cleanup(blob)
      raise Payroll::Workflow::Conflict, "Private recovery evidence upload is unavailable", cause: nil
    end

    def cleanup(blob)
      return unless blob&.persisted?
      return if PayrollRazorpayRecoveryDocument.exists?(blob_id: blob.id) || blob.attachments.exists?

      blob.purge
    rescue StandardError
      Rails.logger.warn("Razorpay recovery evidence upload cleanup requires review")
    end

    def remove_rolled_back_file(blob)
      blob.service.delete(blob.key)
    rescue StandardError
      Rails.logger.warn("Razorpay recovery evidence upload cleanup requires review")
    end
end
