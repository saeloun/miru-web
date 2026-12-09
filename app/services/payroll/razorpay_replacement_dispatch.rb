# frozen_string_literal: true

module Payroll
  class RazorpayReplacementDispatch
    def initialize(run)
      @run = run
      @evidence = RazorpayRecoveryEvidence.new(run)
    end

    def submit!(actor:, payout_id:, preparation_reference:, expected_digest:)
      command = { actor:, payout_id:, preparation_reference:, expected_digest: }
      dispatch = @evidence.with_approved_preparation(**command) do |preparation:, original:, source:, **|
        claim = PayrollRazorpayReplacementDispatch.find_by(preparation:) || begin
          ensure_test_write!(source)
          verify_eligibility!(preparation, original)
          payload = payout_payload(preparation, original, source)
          PayrollRazorpayReplacementDispatch.create!(preparation:, claimed_by: actor, amount_minor: original.amount_minor,
            source_context_digest: original.source_context_digest, fund_account_id: original.validated_fund_account_id,
            payload_digest: payload_digest(payload), claimed_at: Time.current, wire_admission_enabled: true)
        end
        if claim.wire_admission_pending?
          after_durable_commit { admit_wire!(claim, command, source) }
        end
        claim
      end
      dispatch.reload
    end

    def readback!(actor:, payout_id:, preparation_reference:)
      claim = nil
      @evidence.with_retained_preparation(actor:, payout_id:, preparation_reference:) do |preparation, original|
        claim = PayrollRazorpayReplacementDispatch.lock.find_by!(preparation:)
        source = retained_test_source(claim, original)
        next claim unless source

        client = PaymentProviders::RazorpayClient.new(provider: source)
        body = if claim.provider_payout_id
          client.fetch_bank_payout(claim.provider_payout_id)
        else
          unique_readback(client, claim, preparation, original, source)
        end
        record_response(claim, preparation, original, body, read_source: source)
        claim
      end
    rescue PaymentProviders::RazorpayClient::Error, ActiveRecord::RecordNotUnique
      claim.reload
    end

    def replacement_credit_test_source(claim, original)
      retained_test_source(claim, original)
    end

    def verify_processed_test_detail!(claim, original, source:)
      if source&.razorpay_configured? && RazorpayWrites.environment_for(source.key_id) == "test" &&
          claim.source_context_digest == original.source_context_digest && original.source_matches?(source) &&
          claim.original_payout_id == original.id && original.payroll_run_id == @run.id &&
          claim.status == "processed" && claim.provider_payout_id.present?
        body = PaymentProviders::RazorpayClient.new(provider: source).fetch_bank_payout(claim.provider_payout_id)
        return Time.current if observation_status(claim, claim.preparation, original, body, source) == "processed"
      end

      raise Workflow::Conflict, "The exact test replacement payout could not be verified as processed"
    rescue PaymentProviders::RazorpayClient::Error
      raise Workflow::Conflict, "The exact test replacement payout could not be verified as processed", cause: nil
    end

    private

      def retained_test_source(claim, original)
        source = PaymentsProvider.lock.find_by(company_id: @run.company_id, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true)
        if source&.razorpay_configured? && RazorpayWrites.environment_for(source.key_id) == "test" &&
            claim.source_context_digest == original.source_context_digest && original.source_matches?(source)
          source
        end
      end

      def unique_readback(client, claim, preparation, original, source)
        result = client.find_bank_payouts(reference_id: provider_reference(preparation), fund_account_id: claim.fund_account_id)
        return unless result.is_a?(Hash) && result["entity"] == "collection" && result["count"].eql?(1)
        items = result["items"]
        return unless items.is_a?(Array) && items.one?

        evidence = items.first
        listed_status = observation_status(claim, preparation, original, evidence, source)
        return unless listed_status

        detail = client.fetch_bank_payout(evidence.fetch("id"))
        actual_status = observation_status(claim, preparation, original, detail, source)
        return unless actual_status && detail["id"] == evidence["id"]
        return unless listed_status == actual_status || PayrollRazorpayReplacementDispatch.provider_transition_allowed?(listed_status, actual_status)

        detail
      end

      def admit_wire!(claim, command, claimed_source)
        @evidence.with_approved_preparation(**command) do |preparation:, original:, source:, approval:|
          next unless claim.reload.wire_admission_pending?
          next unless verified_dispatch_payload(claim, preparation, original, source, claimed_source)

          admission = PayrollRazorpayWireAdmission.create!(dispatch: claim, approval:, admitted_at: Time.current)
          after_durable_commit { transmit!(admission, claim, command, source) }
        end
      rescue ActiveRecord::RecordNotUnique, Workflow::Conflict, Workflow::NotAuthorized
        nil
      end

      def after_durable_commit
        ActiveRecord.after_all_transactions_commit do
          PayrollRazorpayReplacementDispatch.with_connection do |connection|
            yield unless connection.transaction_open?
          end
        end
      end

      def transmit!(admission, claim, command, admitted_source)
        wire_started = false
        @evidence.with_approved_preparation(**command) do |preparation:, original:, source:, approval:|
          next unless admission.approval_id == approval.id
          next unless claim.reload.status == "submission_unknown" && claim.provider_payout_id.nil?

          payload = verified_dispatch_payload(claim, preparation, original, source, admitted_source)
          next unless payload

          wire_started = true
          body = PaymentProviders::RazorpayClient.new(provider: source).create_bank_payout(payload, idempotency_key: preparation.reference)
          record_response(claim, preparation, original, body)
        end
      rescue PaymentProviders::RazorpayClient::NotSent
        wire_started = false
      rescue PaymentProviders::RazorpayClient::Error, ActiveRecord::RecordNotUnique, Workflow::Conflict, Workflow::NotAuthorized
        nil
      ensure
        stop_before_wire!(admission, claim) unless wire_started
      end

      def stop_before_wire!(admission, claim)
        @run.with_lock do
          claim.lock!
          next unless claim.status == "submission_unknown" && claim.provider_payout_id.nil? && admission.reload.stopped_before_wire_at.nil?

          admission.update!(stopped_before_wire_at: Time.current)
        end
      end

      def verified_dispatch_payload(claim, preparation, original, source, expected_source)
        ensure_test_write!(source)
        verify_eligibility!(preparation, original)
        payload = payout_payload(preparation, original, source)
        return unless claim.preparation_id == preparation.id && claim.payload_digest == payload_digest(payload)
        return unless expected_source.id == source.id && expected_source.key_id == source.key_id && expected_source.key_secret == source.key_secret

        payload
      end

      def ensure_test_write!(source)
        return if RazorpayWrites.environment_for(source.key_id) == "test" && RazorpayWrites.enabled?(@run.company_id, "test")

        raise Workflow::Conflict, "Razorpay replacement requires enabled test-mode writes"
      end

      def verify_eligibility!(preparation, original)
        unless original.amount_minor >= 100 && original.validation_status == "active" && original.name_match == "matched" &&
            original.validated_fund_account_id.to_s.match?(/\Afa_[A-Za-z0-9]+\z/)
          raise Workflow::Conflict, "Replacement requires the original validated beneficiary and approved amount"
        end

        blockers = IndiaHandoff.new(@run).preview(employment_id: original.employment_id).fetch(:blockers)
        if blockers.include?("pto_recovery_return_review") && reviewed_returned_pto?(preparation, original)
          blockers.delete("pto_recovery_return_review")
        end
        alternate = PayrollIndiaHandoff.active.exists?(payroll_run: @run, employment_id: original.employment_id)
        return if blockers.empty? && !alternate

        raise Workflow::Conflict, "Resolve other India payout blockers before submitting the replacement"
      end

      def reviewed_returned_pto?(preparation, original)
        approval = preparation.replacement_approval
        line = approval.payroll_revision.payroll_payload.fetch("lines").find { |entry| entry["employment_id"] == original.employment_id }
        pto = line&.dig("source_snapshot", "pto")
        return false unless pto

        decision_ids = Array(pto["historical_decision_ids"]).dup
        decision_ids << pto["decision_id"] if pto["unpaid_hours"].to_d.positive?
        returned = PayrollPtoRecovery.heads.where(company_id: @run.company_id, employment_id: original.employment_id,
          payroll_pto_entry_id: decision_ids, kind: "returned_review").pluck(:id)
        verified = approval.return_review.details.fetch("pto").select { |entry| entry["kind"] == "returned_review" }.pluck("id")
        returned.any? && (returned - verified).empty?
      end

      def payout_payload(preparation, original, source)
        {
          account_number: source.payout_account_number, amount: original.amount_minor, currency: "INR", mode: "NEFT",
          purpose: "salary", fund_account_id: original.validated_fund_account_id,
          queue_if_low_balance: true, reference_id: provider_reference(preparation), narration: "Salary"
        }
      end

      def provider_reference(preparation)
        "rep-#{preparation.reference}"
      end

      def payload_digest(payload)
        key = ActiveRecord::Encryption.config.deterministic_key
        raise Workflow::Conflict, "Replacement requires the payroll reference key" unless key.is_a?(String) && key.present?

        OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(["razorpay_replacement_dispatch:v1", payload]))
      end

      def record_response(claim, preparation, original, body, read_source: nil)
        status = observation_status(claim, preparation, original, body, read_source)
        claim.observe_provider_status!(body.fetch("id"), status) if status
      end

      def observation_status(claim, preparation, original, body, read_source)
        return unless body.is_a?(Hash)

        id = body["id"]
        status = body["status"] == "initiated" ? "processing" : body["status"]
        return unless body.values_at("entity", "mode", "purpose", "currency") == %w[payout NEFT salary INR] &&
          body["reference_id"] == provider_reference(preparation) && body["fund_account_id"] == claim.fund_account_id &&
          body["amount"].eql?(claim.amount_minor) && id.is_a?(String) && id.match?(/\Apout_[A-Za-z0-9]+\z/) &&
          id != original.razorpay_payout_id && (claim.provider_payout_id.nil? || claim.provider_payout_id == id) &&
          !PayrollRazorpayPayout.exists?(razorpay_payout_id: id) && PayrollRazorpayReplacementDispatch::OBSERVED_STATUSES.include?(status)
        return if read_source && !original.source_matches?(read_source, account_number: body["debit_account_number"])

        status
      end
  end
end
