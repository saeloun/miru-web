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
    User.uncached { authorize!(actor) }
    [bytes, type]
  end

  def record_bank_return!(actor:, payout_id:, document_id:, expected_digest:, amount:, returned_on:, reference:)
    authorize!(actor)
    payout = find_payout(payout_id)
    values = Payroll::IndiaCredit.attributes(@run, amount:, credited_on: returned_on, reference:)
    statement = documents.where(payroll_razorpay_payout: payout).find(document_id)
    Payroll::BillingEvidence.read_file!(statement.blob, statement.details.fetch("file"))
    locked(actor, payout) do
      identity = capture_identity!(payout, expected_digest)
      validate_bank_return!(payout, statement, identity, values.fetch(:credited_on))
      record_return_entry!(payout, statement, actor, values)
    end
  rescue ActiveRecord::RecordNotUnique
    raise Payroll::Workflow::Conflict, "This bank return reference has already been recorded", cause: nil
  end

  def confirm_full_return!(actor:, payout_id:, expected_digest:, reason:)
    authorize!(actor)
    payout = find_payout(payout_id)
    reason = return_review_reason!(reason)
    captured, statements = locked(actor, payout) do
      identity = capture_identity!(payout, expected_digest)
      existing = replay_return_review(payout, actor, reason)
      return existing if existing

      capture_return_review!(payout, identity)
    end
    statements.each { |statement| Payroll::BillingEvidence.read_file!(statement.blob, statement.details.fetch("file")) }

    locked(actor, payout) do
      identity = capture_identity!(payout, expected_digest)
      replay_return_review(payout, actor, reason) || begin
        current, = capture_return_review!(payout, identity)
        unless current == captured
          raise Payroll::Workflow::Conflict, "The payout or its reviewed settlement records changed"
        end

        return_reviews.create!(payroll_razorpay_payout: payout, review_revision: @run.current_revision,
          actor:, reason:, amount_minor: payout.amount_minor, details: captured)
      end
    end
  end

  def bind_replacement_revision!(actor:, payout_id:, expected_digest:)
    with_verified_replacement(actor, payout_id, expected_digest) do |_, review, revision|
      approvals = revision.payroll_approvals.index_by(&:stage)
      PayrollRazorpayReplacementApproval.find_or_create_by!(company_id: @run.company_id, return_review: review,
        payroll_revision: revision, accounts_approval: approvals.fetch("accounts"), final_approval: approvals.fetch("final"))
    end
  end

  def prepare_replacement!(actor:, payout_id:, approval_id:, expected_digest:)
    with_verified_replacement(actor, payout_id, expected_digest) do |payout, review, revision|
      approval = approved_replacement!(approval_id, review, revision)
      employment = payout.employment
      employment.with_lock do
        verify_replacement_bank_context!(payout, employment)
        existing = PayrollRazorpayReplacementPreparation.find_by(original_payout: payout, replacement_approval: approval)
        next existing if existing

        if claimed_dispatch(payout)
          raise Payroll::Workflow::Conflict, "A replacement dispatch is already recorded for this payout"
        end

        PayrollRazorpayReplacementPreparation.create!(original_payout: payout, replacement_approval: approval,
          prepared_by: actor, reference: SecureRandom.uuid)
      end
    end
  end

  def with_approved_preparation(actor:, payout_id:, preparation_reference:, expected_digest:)
    with_verified_replacement(actor, payout_id, expected_digest) do |payout, review, revision|
      preparation = retained_preparation!(payout, preparation_reference)
      raise Payroll::Workflow::Conflict, "Select the prepared Razorpay replacement" unless preparation.prepared_by_id == actor.id

      approval = dispatch_approval!(preparation, review, revision)
      employment = payout.employment
      employment.with_lock do
        source = verify_replacement_bank_context!(payout, employment)
        yield preparation:, original: payout, source:, approval:
      end
    end
  end

  def with_retained_preparation(actor:, payout_id:, preparation_reference:)
    authorize!(actor, stage: "final")
    payout = find_payout(payout_id)
    locked(actor, payout, stage: "final") do
      unless payout.payout_status == "reversed" && recordable?(payout)
        raise Payroll::Workflow::Conflict, "Readback requires the retained original Razorpay payout"
      end

      result = yield retained_preparation!(payout, preparation_reference), payout
      User.uncached { authorize!(actor, stage: "final") }
      result
    end
  end

  def replacement_approval_status(actor:, payout_id:, expected_digest:)
    authorize!(actor, stage: "final")
    payout = find_payout(payout_id)
    locked(actor, payout, stage: "final") do
      revision = current_recovery_revision!(expected_digest)
      review = return_reviews.find_by(payroll_razorpay_payout: payout)
      unless review && payout.payout_status == "reversed" && recordable?(payout)
        next { status: "awaiting_full_return" }
      end

      if (dispatch = claimed_dispatch(payout))
        next claimed_replacement_status(dispatch, payout, actor:, review:, revision:)
      end

      next { status: "awaiting_payroll_approvals" } unless replacement_revision_approved?(review, revision)

      approval = PayrollRazorpayReplacementApproval.find_by(company_id: @run.company_id, return_review: review, payroll_revision: revision)
      next { status: "ready", revision_number: revision.number } unless approval

      preparation = PayrollRazorpayReplacementPreparation.find_by(replacement_approval: approval)
      { id: approval.id.to_s, status: "recorded", revision_number: revision.number, preparation_id: preparation&.reference }.compact
    end
  end

  def list(actor:, payout_id:)
    authorize!(actor)
    payout = find_payout(payout_id)
    records = documents.where(payroll_razorpay_payout: payout).order(id: :desc).to_a
    result = {
      can_record: recordable?(payout),
      recovery_documents: records.map { |document| { id: document.id.to_s, kind: document.kind } }
    }
    if payout.payout_status == "reversed"
      recorded = bank_returns_for(payout).sum(:amount_minor)
      review = return_reviews.find_by(payroll_razorpay_payout: payout)
      result[:bank_return] = { recorded_minor: recorded, remaining_minor: payout.amount_minor - recorded,
                               statement_ids: bank_return_statement_ids(payout, records) }
      result[:can_confirm_full_return] = recordable?(payout) && recorded == payout.amount_minor && review.nil?
      result[:return_review] = { id: review.id.to_s } if review
      credit = replacement_credit_status(payout) if payout.credit_settled_at && !payout.released_at
      result[:replacement_credit] = credit if credit
    end
    result
  end

  private

    def claimed_dispatch(payout)
      preparations = PayrollRazorpayReplacementPreparation.where(original_payout: payout).select(:id)
      PayrollRazorpayReplacementDispatch.find_by(preparation_id: preparations)
    end

    def replacement_credit_status(payout)
      dispatch = claimed_dispatch(payout)
      return unless dispatch

      if PayrollRazorpayReplacementCreditEvidence.exists?(company_id: @run.company_id, dispatch:)
        return { status: dispatch.status == "processed" ? "recorded" : "under_review" }
      end

      return { status: "held" } unless dispatch.wire_admission_enabled? && dispatch.status == "processed" &&
          dispatch.provider_payout_id.present? && dispatch.amount_minor == payout.amount_minor &&
          dispatch.source_context_digest == payout.source_context_digest && dispatch.fund_account_id == payout.validated_fund_account_id &&
          PayrollRazorpayWireAdmission.active.exists?(dispatch:) && payout.bank_credit&.amount_minor == payout.amount_minor &&
          retained_test_source?(payout)

      { status: "ready", preparation_id: dispatch.preparation.reference }
    end

    def claimed_replacement_status(dispatch, payout, actor:, review:, revision:)
      preparation = dispatch.preparation
      admission = PayrollRazorpayWireAdmission.active.find_by(dispatch:)
      approval = admission&.approval || preparation.replacement_approval
      held = { id: approval.id.to_s, status: "recorded", revision_number: approval.payroll_revision.number,
               preparation_id: preparation.reference }
      return held unless dispatch.wire_admission_enabled? && preparation.prepared_by_id == actor.id && retained_test_source?(payout)

      approved = replacement_revision_approved?(review, revision)
      unless dispatch.wire_admission_pending?
        return held.merge(dispatch_status: dispatch.status, can_readback: approved)
      end

      return { status: "awaiting_payroll_approvals" } unless approved
      return held unless resumable_revision?(payout, revision)

      current_approval = PayrollRazorpayReplacementApproval.find_by(company_id: @run.company_id, return_review: review, payroll_revision: revision)
      status = { status: "ready", revision_number: revision.number, preparation_id: preparation.reference }
      return status unless current_approval

      status.merge(id: current_approval.id.to_s, status: "recorded", can_resume: Payroll::RazorpayWrites.enabled?(@run.company_id, "test"))
    end

    def retained_test_source?(payout)
      source = PaymentsProvider.find_by(company_id: @run.company_id, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true)
      source&.razorpay_configured? && Payroll::RazorpayWrites.environment_for(source.key_id) == "test" && payout.source_matches?(source)
    end

    def resumable_revision?(payout, revision)
      verified_replacement_context!(payout, revision.digest)
      verify_replacement_bank_context!(payout, payout.employment)
      true
    rescue Payroll::Workflow::Conflict
      false
    end

    def retained_preparation!(payout, reference)
      if reference.is_a?(String) && reference.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/)
        preparation = PayrollRazorpayReplacementPreparation.find_by(original_payout: payout, reference:)
      end
      preparation || raise(Payroll::Workflow::Conflict, "Select the prepared Razorpay replacement")
    end

    def authorize!(actor, stage: "accounts")
      Payroll::Entitlement.require!(@run.company_id)
      reviewer_column = stage == "final" ? :final_reviewer_id : :accounts_reviewer_id
      return if actor && @run.eligible_actor?(actor, stage) &&
        User.kept.exists?(id: actor.id, current_workspace_id: @run.company_id) &&
        PayrollRun.where(id: @run.id, company_id: @run.company_id).exists?(reviewer_column => actor.id)

      reviewer_name = stage == "final" ? "owner" : "accounts reviewer"
      raise Payroll::Workflow::NotAuthorized, "The assigned active #{reviewer_name} in this workspace is required"
    end

    def find_payout(id)
      PayrollRazorpayPayout.where(company_id: @run.company_id, payroll_run_id: @run.id).find(id)
    end

    def locked(actor, payout, stage: "accounts")
      @run.with_lock do
        payout.lock!
        authorize!(actor, stage:)
        yield
      end
    end

    def documents
      PayrollRazorpayRecoveryDocument.where(company_id: @run.company_id)
    end

    def bank_returns_for(payout)
      PayrollRazorpayBankReturn.where(company_id: @run.company_id, payroll_razorpay_payout: payout)
    end

    def return_reviews
      PayrollRazorpayReturnReview.where(company_id: @run.company_id)
    end

    def return_review_reason!(reason)
      unless reason.is_a?(String) && reason.valid_encoding? && reason.strip.length.between?(1, 1000) &&
          !reason.match?(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/)
        raise Payroll::ConsultantReview::InvalidInput, "Record how the full bank return was verified"
      end

      reason.strip
    end

    def replay_return_review(payout, actor, reason)
      review = return_reviews.find_by(payroll_razorpay_payout: payout)
      if review && (review.actor_id != actor.id || review.review_revision_id != @run.current_revision.id || review.reason != reason)
        raise Payroll::Workflow::Conflict, "A different full return review has already been recorded"
      end
      review
    end

    def capture_return_review!(payout, identity)
      entries = bank_returns_for(payout).order(:id).to_a
      unless payout.payout_status == "reversed" && payout.razorpay_payout_id.present? && payout.submitted_at.present? &&
          entries.sum(&:amount_minor) == payout.amount_minor
        raise Payroll::Workflow::Conflict, "Record the full original payout amount before confirming the return"
      end

      statements = documents.where(payroll_razorpay_payout: payout, id: entries.map(&:payroll_razorpay_recovery_document_id)).order(:id).to_a
      credit = payout.bank_credit
      validate_original_credit!(payout, credit)
      validate_review_statements!(payout, identity, entries, statements, credit&.credited_on)
      details = payout.employment.with_lock { settlement_records(payout, credit) }.merge(
        "payout" => identity,
        "return_entries" => entries.map { |entry| entry.slice("id", "amount_minor", "returned_on", "review_revision_id", "payroll_razorpay_recovery_document_id") },
        "statements" => statements.map { |statement| { "id" => statement.id, "blob_id" => statement.blob_id, "file" => statement.details.fetch("file") } }
      )
      [details, statements]
    end

    def with_verified_replacement(actor, payout_id, expected_digest)
      authorize!(actor, stage: "final")
      payout = find_payout(payout_id)
      statements = locked(actor, payout, stage: "final") { verified_replacement_context!(payout, expected_digest).last }
      statements.each { |statement| Payroll::BillingEvidence.read_file!(statement.blob, statement.details.fetch("file")) }

      locked(actor, payout, stage: "final") do
        review, revision, = verified_replacement_context!(payout, expected_digest)
        yield payout, review, revision
      end
    end

    def approved_replacement!(id, review, revision)
      approvals = revision.payroll_approvals.index_by(&:stage)
      approval = PayrollRazorpayReplacementApproval.find_by(id:, company_id: @run.company_id, return_review: review,
        payroll_revision: revision, accounts_approval: approvals.fetch("accounts"), final_approval: approvals.fetch("final")) if id.to_s.match?(/\A[1-9]\d*\z/)
      return approval if approval

      raise Payroll::Workflow::Conflict, "Record replacement approval for this payout and current payroll revision"
    end

    def dispatch_approval!(preparation, review, revision)
      dispatch = PayrollRazorpayReplacementDispatch.find_by(preparation:)
      admission = PayrollRazorpayWireAdmission.active.find_by(dispatch:) if dispatch
      approval_id = admission&.approval_id || preparation.replacement_approval_id
      if dispatch&.wire_admission_pending? &&
          preparation.replacement_approval.payroll_revision_id != revision.id
        approval_id = PayrollRazorpayReplacementApproval.find_by(company_id: @run.company_id, return_review: review,
          payroll_revision: revision)&.id
      end
      approved_replacement!(approval_id, review, revision)
    end

    def verify_replacement_bank_context!(payout, employment)
      source = PaymentsProvider.lock.find_by(company_id: @run.company_id, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true)
      unless source&.razorpay_configured? && payout.source_matches?(source)
        raise Payroll::Workflow::Conflict, "Replacement requires the original RazorpayX funding source"
      end

      details = Payroll::IndiaReport.bank_details(employment)
      unless Payroll::IndiaReport.bank_complete?(details) && Payroll::MercurySetup.digest(details.sort.to_h) == payout.bank_details_digest
        raise Payroll::Workflow::Conflict, "Replacement requires the original verified bank details"
      end
      source
    end

    def verified_replacement_context!(payout, expected_digest)
      identity = capture_identity!(payout, expected_digest)
      review = return_reviews.find_by(payroll_razorpay_payout: payout)
      revision = @run.current_revision
      unless review && replacement_revision_approved?(review, revision)
        raise Payroll::Workflow::Conflict, "Verify the full bank return and get both approvals on a newer payroll revision"
      end

      retained = review.details
      line = revision.payroll_payload.fetch("lines").find { |entry| entry["employment_id"] == payout.employment_id }
      details, statements = capture_return_review!(payout, identity.merge("capture_revision_digest" => review.review_revision.digest))
      unless line && Payroll::IndiaHandoff.line_digest(line) == retained.dig("payout", "original_line_digest") &&
          details.as_json == retained
        raise Payroll::Workflow::Conflict, "The original payout, reviewed settlement records, or approved terms changed"
      end

      [review, revision, statements]
    end

    def replacement_revision_approved?(review, revision)
      revision && revision.number > review.review_revision.number &&
        Payroll::ConsultantInvoiceIssue.revision_intact?(@run, revision) && Payroll::Workflow.new(@run).status == "approved"
    end

    def validate_review_statements!(payout, identity, entries, statements, credited_on)
      statements_by_id = statements.index_by(&:id)
      entries.each do |entry|
        statement = statements_by_id.fetch(entry.payroll_razorpay_recovery_document_id) do
          raise Payroll::Workflow::Conflict, "A retained bank statement is unavailable"
        end
        validate_bank_return!(payout, statement, identity, entry.returned_on)
        if credited_on && entry.returned_on < credited_on
          raise Payroll::Workflow::Conflict, "A bank return predates the original confirmed credit"
        end
      end
    end

    def validate_original_credit!(payout, credit)
      return if credit.nil? && payout.credit_settled_at.nil?
      return if credit && credit.company_id == @run.company_id && credit.amount_minor == payout.amount_minor

      raise Payroll::Workflow::Conflict, "The original bank credit needs review before confirming the return"
    end

    def settlement_records(payout, credit)
      original = { company_id: @run.company_id, payroll_run_id: @run.id, employment_id: payout.employment_id,
                   payroll_revision_id: payout.payroll_revision_id }
      expenses = PayrollExpenseReservation.where(original).order(:id).includes(:expense).map do |claim|
        claim.slice("id", "expense_id", "amount_minor", "settled_at", "released_at").merge("paid_at" => claim.expense.paid_at)
      end
      pto = PayrollPtoRecovery.heads.where(original).order(:id).map do |entry|
        entry.slice("id", "previous_recovery_id", "payroll_pto_entry_id", "kind", "amount_minor")
      end
      invoice = PayrollConsultantInvoice.find_by(company_id: @run.company_id, payroll_run_id: @run.id,
        employment_id: payout.employment_id, payroll_razorpay_payout_id: payout.id)
      {
        "credit" => credit&.slice("id", "amount_minor", "credited_on"),
        "expenses" => expenses,
        "pto" => pto,
        "invoice" => invoice&.slice("id", "payroll_revision_id", "pdf_blob_id", "original_blob_id")
      }
    end

    def bank_return_statement_ids(payout, records)
      return [] unless payout.razorpay_payout_id.present? && payout.submitted_at.present?

      identity = capture_identity!(payout, @run.current_revision&.digest)
      records.filter_map { |statement| statement.id.to_s if matches_reversal?(statement, identity) }
    rescue Payroll::Workflow::Conflict
      []
    end

    def matches_reversal?(statement, identity)
      statement.kind == "bank_statement" &&
        statement.details.fetch("payout").except("capture_revision_digest") == identity.except("capture_revision_digest")
    end

    def validate_bank_return!(payout, statement, identity, returned_on)
      unless payout.payout_status == "reversed" && payout.razorpay_payout_id.present? && payout.submitted_at.present?
        raise Payroll::Workflow::Conflict, "Bank return recording requires the original reversed payout"
      end
      unless matches_reversal?(statement, identity)
        raise Payroll::Workflow::Conflict, "Choose a bank statement captured for this reversed payout"
      end
      if returned_on < payout.submitted_at.in_time_zone(@run.company.resolved_time_zone).to_date
        raise Payroll::ConsultantReview::InvalidInput, "The bank return date must be on or after the original submission"
      end
      if payout.bank_credit&.credited_on && returned_on < payout.bank_credit.credited_on
        raise Payroll::ConsultantReview::InvalidInput, "The bank return date must be on or after the original confirmed credit"
      end
    end

    def record_return_entry!(payout, statement, actor, values)
      attributes = values.except(:credited_on).merge(returned_on: values.fetch(:credited_on), payroll_razorpay_recovery_document: statement)
      returns = bank_returns_for(payout)
      existing = returns.find_by(reference_digest: attributes.fetch(:reference_digest))
      if existing
        return existing if existing.amount_minor == attributes[:amount_minor] && existing.returned_on == attributes[:returned_on] &&
          existing.payroll_razorpay_recovery_document_id == statement.id

        raise Payroll::Workflow::Conflict, "This bank return reference conflicts with the recorded return"
      end
      if returns.sum(:amount_minor) + attributes.fetch(:amount_minor) > payout.amount_minor
        raise Payroll::Workflow::Conflict, "Bank returns exceed the original payout principal"
      end

      returns.create!(**attributes, actor:, review_revision: @run.current_revision)
    end

    def capture_identity!(payout, expected_digest)
      current_recovery_revision!(expected_digest)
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

    def current_recovery_revision!(expected_digest)
      revision = @run.current_revision
      unless revision&.digest == expected_digest && expected_digest.present?
        raise Payroll::Workflow::Conflict, "Payroll revision changed before recovery evidence was recorded"
      end

      revision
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
