# frozen_string_literal: true

class Payroll::RemittanceDocuments
  def initialize(payment, actor:)
    @payment, @actor = payment, actor
  end

  def summary
    authorize!(:show?)
    records = documents.includes(:uploader).order(id: :desc).to_a
    invoice = PayrollConsultantInvoice.find_by(**invoice_source, company_id: @payment.company_id,
      payroll_run_id: @payment.payroll_run_id, employment_id: @payment.employment_id)
    { **payment_summary, id: @payment.id.to_s, period: @payment.payroll_run.period.strftime("%Y-%m"),
      source: razorpay? ? "razorpay" : "mercury", document_kinds:,
      status: records.empty? ? "missing" : "received",
      follow_up_required: records.empty? && awaiting_evidence?,
      can_upload: policy.create?, invoice_id: invoice&.id&.to_s,
      documents: records.map { |entry| receipt(entry) } }
  end

  def record!(kind:, reason:, expected_document_id:, idempotency_key:, file:)
    authorize!(:create?)
    validate_input!(kind, reason, expected_document_id, idempotency_key)
    descriptor = Payroll::BillingEvidence.file_descriptor(file)
    identity = razorpay? ? ["razorpay", @payment.id] : [@payment.id]
    command = Payroll::ConsultantInvoicePreparation.digest([*identity, kind, reason, expected_document_id.to_s, descriptor])
    existing = locked { replay(idempotency_key, command) || (check_head!(kind, expected_document_id); nil) }
    return existing if existing

    staged = upload(file, descriptor)
    locked do
      replay(idempotency_key, command) || begin
        head = check_head!(kind, expected_document_id)
        documents.create!(uploader: @actor, previous_document: head, blob: staged, document_kind: kind,
          idempotency_key:, command_digest: command, details: { "reason" => reason.strip, "file" => descriptor.merge("checksum" => staged.checksum) })
      end
    end
  rescue ActiveRecord::RecordNotUnique
    raise Payroll::Workflow::Conflict, "Document history changed; reload before submitting"
  ensure
    cleanup(staged)
  end

  def download(id)
    authorize!(:show?)
    record = documents.find(id)
    bytes, type = Payroll::BillingEvidence.read_file!(record.blob, record.details.fetch("file"))
    authorize!(:show?)
    [bytes, type, "#{record.document_kind}-#{record.id}.#{Payroll::BillingEvidence::TYPES.fetch(type)}"]
  end

  private

    def documents
      PayrollRemittanceDocument.where(**document_source, company_id: @payment.company_id)
    end

    def razorpay?
      @payment.is_a?(PayrollRazorpayPayout)
    end

    def document_source
      razorpay? ? { payroll_razorpay_payout_id: @payment.id } : { payroll_payment_instruction_id: @payment.id }
    end

    def invoice_source
      razorpay? ? document_source : { payroll_payment_group_id: @payment.payroll_payment_group_id }
    end

    def document_kinds
      razorpay? ? PayrollRemittanceDocument::RAZORPAY_KINDS : PayrollRemittanceDocument::KINDS
    end

    def payment_summary
      if razorpay?
        { beneficiary: "primary", credit_state: @payment.payout_status == "processed" ? "credited" : "reversed_review",
          payment_state: @payment.payout_status }
      else
        { beneficiary: @payment.beneficiary, credit_state: @payment.credit_state, payment_state: @payment.display_state }
      end
    end

    def awaiting_evidence?
      return @payment.payout_status == "processed" && @payment.released_at.nil? if razorpay?

      %w[partial credited shortfall_resolved].include?(@payment.credit_state) &&
        PayrollPaymentInstruction::CREDIT_BARRED_TRANSACTIONS.exclude?(@payment.transaction_status)
    end

    def policy
      PayrollRemittanceDocumentPolicy.new(@actor, @payment)
    end

    def authorize!(action)
      @payment.reload
      raise Payroll::Workflow::NotAuthorized, "Remittance evidence is unavailable in this workspace" unless policy.public_send(action)
    end

    def locked
      @payment.payroll_run.with_lock do
        locks = razorpay? ? [@payment, @payment.employment] : [@payment.employment, @payment]
        locks.each(&:lock!)
        authorize!(:create?)
        yield
      end
    end

    def replay(key, command)
      existing = PayrollRemittanceDocument.find_by(company_id: @payment.company_id, uploader_id: @actor.id, idempotency_key: key)
      return unless existing
      unless existing.command_digest == command && document_source.all? { |column, id| existing[column] == id }
        raise Payroll::Workflow::Conflict, "This upload command changed; refresh before retrying"
      end

      existing
    end

    def check_head!(kind, expected)
      head = documents.where(document_kind: kind).order(id: :desc).first
      raise Payroll::Workflow::Conflict, "Document history changed; reload before submitting" unless head&.id.to_s == expected.to_s

      head
    end

    def validate_input!(kind, reason, expected, key)
      unless document_kinds.include?(kind) && reason.is_a?(String) && reason.strip.length.between?(1, 1000) && !reason.match?(/[\x00-\x1f\x7f]/) &&
          expected.is_a?(String) && expected.match?(/\A(?:|[1-9]\d{0,18})\z/) && key.is_a?(String) && key.match?(/\A[A-Za-z0-9_-]{1,100}\z/)
        raise Payroll::ConsultantReview::InvalidInput, "Choose a bank document type, a reason, and the current document version"
      end
    end

    def upload(file, descriptor)
      file.tempfile.rewind
      blob = ActiveStorage::Blob.build_after_unfurling(io: file.tempfile, filename: "remittance.#{Payroll::BillingEvidence::TYPES.fetch(descriptor.fetch('content_type'))}",
        content_type: descriptor.fetch("content_type"), identify: false)
      raise Payroll::Workflow::Conflict, "Private evidence storage is required" if blob.service.public?

      blob.save!
      file.tempfile.rewind
      begin
        blob.upload_without_unfurling(file.tempfile)
      rescue StandardError
        raise Payroll::Workflow::Conflict, "Remittance evidence upload is unavailable", cause: nil
      end
      Payroll::BillingEvidence.read_file!(blob, descriptor.merge("checksum" => blob.checksum))
      blob
    rescue StandardError
      cleanup(blob)
      raise
    end

    def cleanup(blob)
      return if blob.nil? || PayrollRemittanceDocument.exists?(blob_id: blob.id) || blob.attachments.exists?

      blob.purge
    rescue StandardError
      Rails.logger.warn("Remittance evidence cleanup requires review")
    end

    def receipt(entry)
      { id: entry.id.to_s, kind: entry.document_kind, previous_document_id: entry.previous_document_id&.to_s,
        reason: entry.details.fetch("reason"), uploaded_at: entry.created_at.iso8601, uploader: entry.uploader.full_name,
        byte_size: entry.details.dig("file", "byte_size"), content_type: entry.details.dig("file", "content_type") }
    end
end
