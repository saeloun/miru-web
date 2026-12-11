# frozen_string_literal: true

class Payroll::RazorpayReplacementCreditEvidence
  STAGED_RECEIPT = "miru_razorpay_replacement_receipt"
  STAGED_RECEIPT_PREFIX = "payroll/razorpay-replacement-receipts/"
  RECORDING_LOCK_WAIT = 40.seconds

  Candidate = Data.define(:original, :dispatch, :admission, :credit, :revision, :source, :evidence) do
    def same_observation?(other)
      observation_identity == other.observation_identity &&
        source.id == other.source.id && source.key_id == other.source.key_id && source.key_secret == other.source.key_secret
    end

    def observation_identity
      [original.id, dispatch.id, dispatch.provider_payout_id, admission.id, admission.approval_id, credit.id, revision.id]
    end
  end

  def self.discard_staged_receipt(blob_id, older_than: nil)
    blob = ActiveStorage::Blob.find_by(id: blob_id)
    return unless blob

    blob.with_lock do
      next unless blob.key.start_with?(STAGED_RECEIPT_PREFIX) && blob.metadata[STAGED_RECEIPT] == true && !blob.service.public?
      next if older_than && blob.created_at > older_than
      next if blob.attachments.exists? || PayrollRazorpayReplacementCreditEvidence.exists?(receipt_blob_id: blob.id)

      blob.delete
      blob.destroy!
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def initialize(run)
    @run = run
    @replacement = Payroll::RazorpayReplacementDispatch.new(run)
  end

  def record!(actor:, payout_id:, preparation_reference:, expected_digest:, amount:, credited_on:, reference:, file:)
    authorize!(actor)
    unless reference.is_a?(String) && reference.valid_encoding?
      raise Payroll::ConsultantReview::InvalidInput, "Provide a valid beneficiary credit reference"
    end

    values = Payroll::IndiaCredit.attributes(@run, amount:, credited_on:, reference:)
    descriptor = Payroll::BillingEvidence.file_descriptor(file)
    validate_locator!(payout_id, preparation_reference)
    command = { actor:, payout_id:, preparation_reference:, expected_digest:, values:, descriptor: }
    blob = nil

    with_recording_lock(payout_id) do
      candidate = with_candidate(**command)
      next verify_replay!(candidate, command) if candidate.evidence

      blob = upload!(file, descriptor)
      record_verified_credit!(candidate, command, blob)
    end
  rescue ActiveRecord::RecordNotUnique
    raise Payroll::Workflow::Conflict, "This replacement credit reference has already been recorded", cause: nil
  ensure
    cleanup(blob)
  end

  private

    def validate_locator!(payout_id, preparation_reference)
      unless (payout_id.is_a?(Integer) || payout_id.is_a?(String)) && payout_id.to_s.match?(/\A[1-9]\d{0,18}\z/) &&
          payout_id.to_i <= 9_223_372_036_854_775_807 && preparation_reference.is_a?(String) &&
          preparation_reference.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/)
        raise Payroll::ConsultantReview::InvalidInput, "Choose the exact original payout and replacement preparation"
      end
    end

    def with_recording_lock(payout_id)
      identity = "payroll:razorpay:replacement-credit:#{@run.id}:#{payout_id}"
      lock_id = Digest::SHA256.digest(identity).unpack1("q>")
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + RECORDING_LOCK_WAIT

      ApplicationRecord.connection_pool.with_connection do |connection|
        ApplicationRecord.uncached do
          until connection.select_value("SELECT pg_try_advisory_lock(#{lock_id})")
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
              raise Payroll::Workflow::Conflict, "Replacement credit is already being checked. Try again."
            end
            sleep 0.2
          end

          begin
            yield
          ensure
            connection.execute("SELECT pg_advisory_unlock(#{lock_id})")
          end
        end
      end
    end

    def with_candidate(actor:, payout_id:, preparation_reference:, expected_digest:, values:, descriptor:)
      @run.with_lock do
        revision = current_revision!(actor, expected_digest)
        original = PayrollRazorpayPayout.open.where(company_id: @run.company_id, payroll_run: @run).lock.find(payout_id)
        preparation = PayrollRazorpayReplacementPreparation.find_by!(original_payout: original, reference: preparation_reference)
        dispatch = PayrollRazorpayReplacementDispatch.lock.find_by!(preparation:)
        admission = PayrollRazorpayWireAdmission.active.lock.find_by(dispatch:)
        original_credit = original.bank_credit
        source = @replacement.replacement_credit_test_source(dispatch, original)
        review = validate_candidate!(original, preparation, dispatch, admission, original_credit, source, values)
        evidence = matching_evidence(dispatch, actor, revision, values, descriptor)

        validate_distinct_evidence!(review, values, descriptor) unless evidence
        candidate = Candidate.new(original:, dispatch:, admission:, credit: original_credit, revision:, source:, evidence:)
        block_given? ? yield(candidate) : candidate
      end
    end

    def current_revision!(actor, expected_digest)
      authorize!(actor)
      revision = @run.current_revision
      return revision if revision && revision.digest == expected_digest

      raise Payroll::Workflow::Conflict, "Payroll revision changed before recording replacement credit. Reload payroll to review the current revision."
    end

    def record_verified_credit!(candidate, command, blob)
      observed_at = @replacement.verify_processed_test_detail!(candidate.dispatch, candidate.original, source: candidate.source)

      ActiveStorage::Blob.transaction do
        receipt = lock_staged_receipt!(blob, command.fetch(:descriptor))
        with_candidate(**command) do |current|
          unless current.same_observation?(candidate) && !current.evidence &&
              !PayrollRazorpayPayout.exists?(razorpay_payout_id: current.dispatch.provider_payout_id)
            raise Payroll::Workflow::Conflict, "Replacement credit changed during verification. Review the current payout and try again."
          end

          PayrollRazorpayReplacementCreditEvidence.create!(**command.fetch(:values), company_id: @run.company_id,
            dispatch: current.dispatch, wire_admission: current.admission, original_credit: current.credit,
            capture_revision: current.revision, actor: command.fetch(:actor), receipt_blob: receipt, observed_at:,
            provider_payout_id: current.dispatch.provider_payout_id, receipt_descriptor: command.fetch(:descriptor).merge("checksum" => receipt.checksum))
        end
      end
    end

    def verify_replay!(candidate, command)
      evidence = candidate.evidence
      ActiveStorage::Blob.transaction do
        receipt = ActiveStorage::Blob.lock.find_by(id: evidence.receipt_blob_id)
        Payroll::BillingEvidence.read_file!(receipt, evidence.receipt_descriptor)

        current = with_candidate(**command)
        unless current.evidence&.id == evidence.id && current.same_observation?(candidate)
          raise Payroll::Workflow::Conflict, "Replacement credit conflicts with retained evidence"
        end

        evidence
      end
    end

    def validate_candidate!(original, preparation, dispatch, admission, credit, source, values)
      approval = admission&.approval
      review = approval&.return_review
      unless dispatch.wire_admission_enabled? && dispatch.status == "processed" && dispatch.provider_payout_id.present? &&
          dispatch.original_payout_id == original.id && dispatch.source_context_digest == original.source_context_digest &&
          dispatch.fund_account_id == original.validated_fund_account_id && original.payout_status == "reversed" &&
          original.credit_settled_at && credit&.company_id == @run.company_id && credit.amount_minor == original.amount_minor &&
          approval&.company_id == @run.company_id && review&.id == preparation.replacement_approval.return_review_id &&
          review.payroll_razorpay_payout_id == original.id && review.amount_minor == original.amount_minor &&
          review.details["credit"] == credit.slice("id", "amount_minor", "credited_on").as_json &&
          original_credit_identity_intact?(original, review) && source
        raise Payroll::Workflow::Conflict, "Replacement requires the verified original credit and an admitted processed payout"
      end

      admitted_revision = approval.payroll_revision
      line = admitted_revision.payroll_payload.fetch("lines").find { |entry| entry["employment_id"] == original.employment_id }
      unless Payroll::ConsultantInvoiceIssue.revision_intact?(@run, admitted_revision) && @run.currency == "INR" &&
          line && line["currency"] == "INR" && line.dig("amounts", "net_minor") == original.amount_minor &&
          Payroll::IndiaHandoff.line_digest(line) == review.details.dig("payout", "original_line_digest") &&
          values.fetch(:amount_minor) == dispatch.amount_minor && dispatch.amount_minor == original.amount_minor
        raise Payroll::Workflow::Conflict, "Beneficiary credit must match the full approved INR amount"
      end

      zone = @run.company.resolved_time_zone
      last_return = PayrollRazorpayBankReturn.where(payroll_razorpay_payout: original).maximum(:returned_on)
      if !last_return || values.fetch(:credited_on) < [last_return, admission.admitted_at.in_time_zone(zone).to_date].max
        raise Payroll::Workflow::Conflict, "Beneficiary credit cannot predate the return or replacement"
      end

      review
    end

    def validate_distinct_evidence!(review, values, descriptor)
      digest = values.fetch(:reference_digest)
      lock_id = Digest::SHA256.digest("payroll:india-credit-reference:#{@run.company_id}:#{digest}").unpack1("q>")
      PayrollRazorpayReplacementCreditEvidence.connection.execute(
        PayrollRazorpayReplacementCreditEvidence.sanitize_sql_array(["SELECT pg_advisory_xact_lock(?)", lock_id])
      )
      if PayrollIndiaCredit.exists?(company_id: @run.company_id, reference_digest: digest) ||
          PayrollRazorpayBankReturn.exists?(company_id: @run.company_id, reference_digest: digest) ||
          review.details.fetch("statements").any? { |statement| statement.dig("file", "sha256") == descriptor.fetch("sha256") }
        raise Payroll::Workflow::Conflict, "Provide distinct evidence of the beneficiary credit"
      end
    end

    def original_credit_identity_intact?(original, review)
      identity = original.slice("bank_details_digest", "source_context_digest", "razorpay_payout_id", "validated_fund_account_id",
        "dispatch_payload_digest").merge("original_revision_digest" => original.payroll_revision.digest,
          "credit_settled_at" => original.credit_settled_at.iso8601(6))
      review.details.fetch("payout").slice(*identity.keys) == identity
    end

    def matching_evidence(dispatch, actor, revision, values, descriptor)
      evidence = PayrollRazorpayReplacementCreditEvidence.find_by(dispatch:)
      return unless evidence

      unless evidence.actor_id == actor.id && evidence.capture_revision_id == revision.id &&
          evidence.reference_digest == values.fetch(:reference_digest) && evidence.amount_minor == values.fetch(:amount_minor) &&
          evidence.credited_on == values.fetch(:credited_on) && evidence.receipt_descriptor.except("checksum") == descriptor
        raise Payroll::Workflow::Conflict, "Replacement credit conflicts with retained evidence"
      end
      evidence
    end

    def authorize!(actor)
      Payroll::Entitlement.require!(@run.company_id)
      allowed = User.uncached do
        actor && actor.id == @run.accounts_reviewer_id && @run.eligible_actor?(actor, "accounts") &&
          User.kept.exists?(id: actor.id, current_workspace_id: @run.company_id)
      end
      raise Payroll::Workflow::NotAuthorized, "The assigned active accounts reviewer in this workspace is required" unless allowed
    end

    def upload!(file, descriptor)
      file.tempfile.rewind
      blob = build_staged_receipt(file, descriptor.fetch("content_type"))
      public_storage = blob.service.public?
      raise Payroll::Workflow::Conflict, "Private beneficiary receipt storage is required" if public_storage

      blob.save!
      ActiveStorage::Blob.current_transaction.after_rollback { delete_rolled_back_file(blob) }
      blob.with_lock do
        file.tempfile.rewind
        blob.upload_without_unfurling(file.tempfile)
        Payroll::BillingEvidence.read_file!(blob, descriptor.merge("checksum" => blob.checksum))
      end
      blob
    rescue StandardError
      cleanup(blob)
      raise if public_storage

      raise Payroll::Workflow::Conflict, "Private beneficiary receipt is unavailable", cause: nil
    end

    def build_staged_receipt(file, type)
      key = "#{STAGED_RECEIPT_PREFIX}#{ActiveStorage::Blob.generate_unique_secure_token}"
      ActiveStorage::Blob.build_after_unfurling(io: file.tempfile, key:,
        filename: "replacement-credit.#{Payroll::BillingEvidence::TYPES.fetch(type)}", content_type: type,
        metadata: { STAGED_RECEIPT => true }, identify: false)
    end

    def lock_staged_receipt!(blob, descriptor)
      receipt = ActiveStorage::Blob.lock.find_by(id: blob.id)
      if receipt && receipt.key == blob.key && receipt.service_name == blob.service_name && receipt.checksum == blob.checksum &&
          receipt.metadata[STAGED_RECEIPT] == true && !receipt.attachments.exists? &&
          !PayrollRazorpayReplacementCreditEvidence.exists?(receipt_blob_id: receipt.id)
        Payroll::BillingEvidence.read_file!(receipt, descriptor.merge("checksum" => receipt.checksum))
        return receipt
      end

      raise Payroll::Workflow::Conflict, "Private beneficiary receipt is unavailable"
    rescue Payroll::Workflow::Conflict
      raise Payroll::Workflow::Conflict, "Private beneficiary receipt is unavailable", cause: nil
    end

    def cleanup(blob)
      return unless blob&.persisted?

      self.class.discard_staged_receipt(blob.id)
    rescue StandardError => error
      Rails.logger.warn({ event: "razorpay_replacement_receipt_cleanup_failed", blob_id: blob.id, error_class: error.class.name }.to_json)
      Payroll::RazorpayReplacementReceiptCleanupJob.enqueue_safely(blob.id)
    end

    def delete_rolled_back_file(blob)
      blob.service.delete(blob.key)
    rescue StandardError
      Rails.logger.warn("Razorpay replacement credit receipt cleanup requires review")
    end
end
