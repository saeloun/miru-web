# frozen_string_literal: true

module Payroll
  class RazorpaySalary
    ORIGINAL_ADMISSION_SWITCH = "MIRU_PAYROLL_RAZORPAY_ORIGINAL_ADMISSION_ENVIRONMENT"
    PAYOUT_STATUSES = %w[queued pending processing processed failed rejected reversed cancelled].freeze

    def initialize(run)
      @run = run
    end

    def review(actor: nil)
      Entitlement.require!(@run.company_id)
      head = @run.current_revision
      lines = head&.payroll_payload&.fetch("lines", []) || []
      source = provider
      {
        writes_enabled: writes_enabled?(source),
        environment: key_environment(source),
        source_account_configured: source&.payout_account_number.present? || false,
        revision_digest: head&.digest,
        lines: lines.filter_map { |line| line_review(line, head, actor:, source:) }
      }
    end

    def validate!(actor:, employment_id:, expected_digest:)
      Entitlement.require!(@run.company_id)
      @run.with_lock do
        authorize!(actor)
        require_current_digest!(expected_digest)
        employment = employment!(employment_id)
        prepared = prepared_line!(employment)
        source = ensure_configured!(provider)
        payout = open_payout(employment.id)
        release_stale!(payout, prepared, source) if payout
        payout = open_payout(employment.id)
        return payout if payout&.validation_status == "active"
        return refresh_validation!(payout, source) if payout&.validation_id.present? && payout.validation_status == "pending"

        request_validation!(payout, actor, employment, prepared, source)
      end
    rescue PaymentProviders::RazorpayClient::Error => error
      conflict!(error.message.to_s.truncate(300))
    end

    def confirm_name!(actor:, payout_id:, expected_digest:)
      mutate(payout_id, expected_digest) do |payout|
        authorize!(actor)
        require_source!(payout, ensure_configured!(provider))
        prepared = prepared_line!(payout.employment)
        blocked!("bank_details_changed") unless payout.bank_details_digest == prepared.dig(:report, "bank_digest")
        blocked!("bank_validation_not_active") unless payout.validation_status == "active"
        blocked!("bank_name_not_pending_review") unless payout.name_match == "review"
        payout.update!(name_match: "matched", name_confirmed_by: actor, name_confirmed_at: Time.current)
      end
    end

    def submit!(actor:, payout_id:, expected_digest:)
      Entitlement.require!(@run.company_id)
      payout = @run.with_lock do
        authorize!(actor)
        require_current_digest!(expected_digest)
        payout = open_payouts.lock.find(record_id(payout_id, "payout_id_invalid"))
        source = ensure_configured!(provider)
        require_source!(payout, source)
        return refresh_payout!(payout, source) if payout.razorpay_payout_id.present?
        require_resumable_claim!(payout, actor, source)

        if payout.dispatch_payload_digest.nil?
          payload = submission_payload!(payout, source)
          payout.update!(dispatch_payload_digest: dispatch_payload_digest(payload))
        end
        payout
      end
      dispatch_payout!(payout.id, actor:, expected_digest:)
    rescue PaymentProviders::RazorpayClient::Error => error
      conflict!(error.message.to_s.truncate(300))
    end

    def refresh!(actor:, payout_id:, expected_digest:)
      mutate(payout_id, expected_digest) do |payout|
        authorize!(actor)
        source = ensure_configured!(provider(include_disabled: true))
        unless payout.source_matches?(source)
          blocked!("razorpay_payout_source_changed") if payout.razorpay_payout_id.blank? || payout.validated_fund_account_id.blank?
          next refresh_original_source_reversal!(payout, source)
        end

        payout = refresh_validation!(payout, source) if payout.validation_id.present? && payout.validation_status == "pending"
        refresh_payout!(payout, source) if payout.razorpay_payout_id.present? || payout.submission_unknown?
      end
    rescue PaymentProviders::RazorpayClient::Error => error
      conflict!(error.message.to_s.truncate(300))
    end

    def match_payout!(actor:, payout_id:, provider_payout_id:, expected_digest:)
      mutate(payout_id, expected_digest) do |payout|
        authorize!(actor)
        unless provider_payout_id.is_a?(String) && provider_payout_id.match?(/\Apout_[A-Za-z0-9]{1,80}\z/)
          blocked!("payout_readback_invalid_id")
        end
        matched = payout.razorpay_payout_id == provider_payout_id
        claimed = payout.submission_unknown? && !payout.pre_network_dispatch? &&
          payout.razorpay_payout_id.nil? && payout.validated_fund_account_id.present?
        unless payout.submitted_at && (matched || claimed) && visible_payout_line?(payout)
          blocked!("payout_readback_unverified")
        end
        next if matched

        status = known_payout_status!(payout, provider_payout_id)
        User.uncached { authorize!(actor) }
        payout.observe_provider_status!(external_id: provider_payout_id, status:, failure_code: nil)
      end
    rescue PaymentProviders::RazorpayClient::Error, ActiveRecord::RecordNotUnique
      blocked!("payout_readback_unverified")
    end

    private

      def known_payout_status!(payout, provider_payout_id)
        source = ensure_configured!(provider(include_disabled: true))
        body = client(source).fetch_bank_payout(provider_payout_id)
        if matches_recovered_payout?(payout, body) && body["id"] == provider_payout_id &&
            payout.source_matches?(source, account_number: body["debit_account_number"])
          status = normalized_payout_status(body.fetch("status"))
          return status unless PayrollRazorpayPayout::NO_TRANSFER_STATUSES.include?(status)
        end

        blocked!("payout_readback_unverified")
      end

      def visible_payout_line?(payout)
        current = @run.current_revision.payroll_payload.fetch("lines")
        original = payout.payroll_revision.payroll_payload.fetch("lines")
        line = current.find { |entry| entry["employment_id"] == payout.employment_id }
        retained = original.find { |entry| entry["employment_id"] == payout.employment_id }
        retained && line && line.values_at("pay_type", "currency") == %w[consultant INR] &&
          line.dig("amounts", "net_minor") == payout.amount_minor && IndiaHandoff.line_digest(line) == IndiaHandoff.line_digest(retained)
      end

      def line_review(line, head, actor:, source:)
        return unless line["pay_type"] == "consultant" && line["currency"] == "INR"

        employment = Employment.find_by(id: line["employment_id"], company_id: @run.company_id)
        return unless employment

        payout = open_payout(employment.id)
        prepared = IndiaHandoff.new(@run).preview(employment_id: employment.id)
        return if prepared[:blockers].include?("funding_not_india") && !payout&.sent?

        details = IndiaReport.bank_details(employment)
        {
          "employment_id" => employment.id, "name" => employment.user.full_name,
          "amount_minor" => line.dig("amounts", "net_minor"),
          "account_mask" => payout&.account_mask || mask(details["bank_account_number"]),
          "bank_digest" => head && IndiaReport.bank_complete?(details) ? MercurySetup.digest(details.sort.to_h) : nil,
          "blockers" => prepared[:blockers] + payout_blockers(employment),
          "payout" => payout && payout_json(payout, resumable: original_submission_resumable?(payout, head, actor:, source:))
        }
      end

      def payout_json(payout, resumable:)
        {
          "id" => payout.id, "validation_status" => payout.validation_status, "name_match" => payout.name_match,
          "registered_name" => payout.registered_name,
          "payout_status" => payout.submission_unknown? ? "submission_unknown" : payout.payout_status,
          "bank_credit_status" => payout.bank_credit_status,
          "bank_credit_recorded" => payout.bank_credit.present?,
          "retryable" => payout.retryable?,
          "original_submission_resumable" => resumable,
          "razorpay_payout_id" => payout.razorpay_payout_id, "failure_code" => payout.failure_code,
          "account_mask" => payout.account_mask, "amount_minor" => payout.amount_minor
        }
      end

      def original_submission_resumable?(payout, head, actor:, source:)
        return false unless actor && payout.original_dispatch_ready? && payout.submitted_by_id == actor.id
        return false unless payout.payroll_revision_id == head&.id && original_admission_enabled?(source) && writes_enabled?(source)

        @run.eligible_actor?(actor, "final") && payout.source_matches?(source)
      end

      def prepared_line!(employment)
        prepared = IndiaHandoff.new(@run).preview(employment_id: employment.id)
        blockers = prepared[:blockers] + payout_blockers(employment)
        blocked!(blockers) if blockers.any?
        report = prepared.fetch(:report)
        details = report.fetch("bank_details")
        blocked!("bank_profile_incomplete") unless IndiaReport.bank_complete?(details)
        amount = report["entitlement_minor"]
        blocked!("invalid_net_amount") unless amount.is_a?(Integer) && amount >= 100
        prepared.merge(details:, amount:)
      end

      def payout_blockers(employment)
        return ["india_handoff_activity"] if PayrollIndiaHandoff.active.exists?(payroll_run: @run, employment:)

        retained_revisions = open_payouts.reservation_activity.where(employment:).select(:payroll_revision_id)
        blockers = []
        stale_reservations = PayrollExpenseReservation.active.where(company_id: @run.company_id, payroll_run: @run, employment:)
          .where.not(payroll_revision_id: @run.current_revision.id).where.not(payroll_revision_id: retained_revisions)
        blockers << "reimbursement_reservation_revision_changed" if stale_reservations.exists?
        stale_pto = PayrollPtoRecovery.heads.where(company_id: @run.company_id, payroll_run: @run, employment:, kind: "reserved")
          .where.not(payroll_revision_id: @run.current_revision.id).where.not(payroll_revision_id: retained_revisions)
        blockers << "pto_reservation_revision_changed" if stale_pto.exists?
        blockers
      end

      def create_payout!(actor, employment, prepared, source)
        report = prepared.fetch(:report)
        open_payouts.create!(
          company_id: @run.company_id, payroll_revision: @run.current_revision, employment:,
          consultant_compensation_id: report["terms_id"], prepared_by: actor, amount_minor: prepared.fetch(:amount),
          bank_details_digest: report["bank_digest"], account_mask: mask(prepared.dig(:details, "bank_account_number")),
          idempotency_key: SecureRandom.uuid, source_context_digest: PayrollRazorpayPayout.source_digest(source)
        )
      end

      def release_stale!(payout, prepared, source)
        retryable = payout.retryable?
        held = payout.sent? && !retryable && !payout.pre_network_dispatch?
        require_source!(payout, source) if held
        current = payout.bank_details_digest == prepared.dig(:report, "bank_digest") &&
          payout.payroll_revision_id == @run.current_revision.id && payout.source_matches?(source)
        return if current && !retryable && (held || payout.dispatch_payload_digest.nil? ||
          payout.dispatch_payload_digest == dispatch_payload_digest(payout_payload(payout, source)))
        blocked!("bank_details_changed_after_payout") if held

        payout.update!(released_at: Time.current)
      end

      def ready_to_pay!(payout, prepared)
        blocked!("bank_details_changed") unless payout.bank_details_digest == prepared.dig(:report, "bank_digest")
        blocked!("approved_amount_changed") unless payout.amount_minor == prepared.fetch(:amount)
        blocked!("bank_validation_pending") if payout.validation_status == "pending"
        blocked!("bank_account_invalid") if payout.validation_status == "invalid"
        blocked!("bank_validation_failed") if payout.validation_status == "failed"
        blocked!("bank_name_needs_review") if payout.name_match == "review"
        blocked!("bank_not_validated") unless payout.validation_status == "active" && payout.name_match == "matched" &&
          payout.validated_fund_account_id.present?
      end

      def request_validation!(payout, actor, employment, prepared, source)
        blocked!("bank_already_paid") if payout&.razorpay_payout_id.present?
        ensure_writable!(source)
        payout ||= create_payout!(actor, employment, prepared, source)
        body = client(source).validate_bank_account(validation_payload(employment, prepared.fetch(:details), source))
        apply_validation!(payout, body, account_name: prepared.dig(:details, "bank_account_name"))
      end

      def apply_validation!(payout, body, account_name:, expected_id: nil)
        status = validation_status!(body, expected_id)
        name = body.dig("validation_results", "registered_name")
        name = name.is_a?(String) ? name.strip.presence : nil
        fund_account_id = body.dig("fund_account", "id") if body["fund_account"].is_a?(Hash)
        if status == "active" && (name.blank? || !fund_account_id.is_a?(String) || !fund_account_id.match?(/\Afa_[A-Za-z0-9]+\z/))
          blocked!("bank_validation_response_invalid")
        end
        match = status == "active" ? (names_match?(name, account_name) ? "matched" : "review") : "pending"
        payout.update!(validation_id: body["id"], validation_status: status, name_match: match,
          validated_fund_account_id: status == "active" ? fund_account_id : nil,
          registered_name: name, validated_at: Time.current, failure_code: nil)
        payout
      end

      def validation_status!(body, expected_id)
        unless body.is_a?(Hash) && body["entity"] == "fund_account.validation" &&
            body["id"].is_a?(String) && body["id"].match?(/\Afav_[A-Za-z0-9]+\z/) &&
            (expected_id.nil? || body["id"] == expected_id) && body["validation_results"].is_a?(Hash)
          blocked!("bank_validation_response_invalid")
        end

        case body["status"]
        when "completed" then body.dig("validation_results", "account_status") == "active" ? "active" : "invalid"
        when "failed" then "failed"
        when "created" then "pending"
        else blocked!("bank_validation_response_invalid")
        end
      end

      def submission_payload!(payout, source)
        unless payout.payroll_revision_id == @run.current_revision.id
          conflict!("Payout was prepared on an earlier revision; check the bank account again")
        end
        ready_to_pay!(payout, prepared_line!(payout.employment))
        ensure_writable!(source)
        payout_payload(payout, source)
      end

      def dispatch_payload_digest(payload)
        key = ActiveRecord::Encryption.config.deterministic_key
        OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(["razorpay_salary_dispatch:v1", payload]))
      end

      def dispatch_payout!(payout_id, actor:, expected_digest:)
        payout, payload, source = claim_dispatch!(payout_id, actor:, expected_digest:)
        return payout unless payload

        body, blocker = dispatch_with_current_provider(payout, payload, source, actor:, expected_digest:)
        return handle_dispatch_blocker!(payout, blocker) if blocker

        payout.with_lock do
          apply_payout!(payout, body) if payout.submission_unknown? && payout.razorpay_payout_id.blank?
        end
        payout
      rescue PaymentProviders::RazorpayClient::Error
        payout
      end

      def dispatch_with_current_provider(payout, payload, source, actor:, expected_digest:)
        phased = payout.original_dispatch_ready?
        if phased
          payload = admit_original_wire!(payout.id, actor:, expected_digest:, source:)
          payout.reload
        end

        PaymentsProvider.transaction do
          current = locked_dispatch_source(source)
          next [nil, "razorpayx_not_configured"] unless current&.razorpay_configured?
          unless payout.source_matches?(current) && source.key_id == current.key_id && source.key_secret == current.key_secret
            next [nil, "razorpay_payout_source_changed"]
          end
          next [nil, "razorpay_writes_disabled"] unless writes_enabled?(current)
          next [nil, "submission_outcome_unknown"] if phased && !original_admission_enabled?(current)

          [client(current).create_bank_payout(payload, idempotency_key: payout.idempotency_key), nil]
        end
      rescue PaymentProviders::RazorpayClient::BankPayoutAuthenticationDeclined
        [nil, "razorpay_payout_authentication_declined"]
      rescue PaymentProviders::RazorpayClient::NotSent
        [nil, PayrollRazorpayPayout::NOT_SENT_FAILURE]
      end

      def handle_dispatch_blocker!(payout, blocker)
        not_sent = blocker == PayrollRazorpayPayout::NOT_SENT_FAILURE
        auth_declined = blocker == "razorpay_payout_authentication_declined"
        pre_send_gate = blocker.in?(%w[razorpayx_not_configured razorpay_payout_source_changed razorpay_writes_disabled])
        if payout.original_dispatch_phase && !not_sent && !auth_declined
          clear_unapplied_claim!(payout, failure_code: PayrollRazorpayPayout::NOT_SENT_FAILURE) if pre_send_gate
          blocked!(blocker)
        end

        failure_code = blocker if not_sent || auth_declined
        cleared = clear_unapplied_claim!(payout, failure_code:)
        blocked!(blocker) if cleared && !not_sent
        payout
      end

      def clear_unapplied_claim!(payout, failure_code:)
        claim = payout.slice("submitted_at", "submitted_by_id", "dispatch_payload_digest", "failure_code", "original_dispatch_phase")
        @run.with_lock do
          payout.lock!
          return false unless payout.submission_unknown? && payout.released_at.nil? && payout.razorpay_payout_id.nil?
          return false unless payout.slice(*claim.keys) == claim
          return false if payout.settled_at || payout.credit_settled_at || payout.bank_credit

          if payout.original_dispatch_phase
            payout.update!(failure_code:)
          else
            payout.update!(submitted_at: nil, submitted_by: nil, failure_code:)
          end
        end
      end

      def claim_dispatch!(payout_id, actor:, expected_digest:)
        outer_transaction = PayrollRazorpayPayout.with_connection(&:transaction_open?)
        @run.with_lock do
          authorize!(actor)
          require_current_digest!(expected_digest)
          payout = open_payouts.lock.find(payout_id)
          return [payout, nil, nil] if payout.razorpay_payout_id.present?
          source = ensure_configured!(provider)
          require_source!(payout, source)
          require_resumable_claim!(payout, actor, source)
          phased = original_admission_enabled?(source)
          conflict!("Retry the payout outside an open database transaction") if phased && outer_transaction
          payout.employment.lock!
          payload = verified_dispatch_payload!(payout, source)

          unless payout.submission_unknown?
            payout.update!(submitted_by: actor, submitted_at: Time.current, failure_code: "submission_outcome_unknown",
              original_dispatch_phase: ("pre_network_v1" if phased))
          end
          [payout, payload, source]
        end
      end

      def admit_original_wire!(payout_id, actor:, expected_digest:, source:)
        if PayrollRazorpayPayout.with_connection(&:transaction_open?)
          conflict!("Retry the payout outside an open database transaction")
        end

        @run.with_lock do
          authorize!(actor)
          require_current_digest!(expected_digest)
          payout = open_payouts.lock.find(payout_id)
          blocked!("submission_outcome_unknown") unless payout.original_dispatch_ready? && payout.submission_unknown?

          payout.employment.lock!
          current = original_dispatch_source!(payout, source)
          require_resumable_claim!(payout, actor, current)

          payload = verified_dispatch_payload!(payout, current)
          payout.update!(original_dispatch_phase: "network_possible_v1", failure_code: "submission_outcome_unknown")
          payload
        end
      end

      def original_dispatch_source!(payout, source)
        current = ensure_configured!(locked_dispatch_source(source))
        require_source!(payout, current)
        unless source.key_id == current.key_id && source.key_secret == current.key_secret
          blocked!("razorpay_payout_source_changed")
        end

        current
      end

      def locked_dispatch_source(source)
        PaymentsProvider.lock.find_by(id: source.id, company_id: @run.company_id, name: source.name, enabled: true)
      end

      def verified_dispatch_payload!(payout, source)
        payload = submission_payload!(payout, source)
        unless payout.dispatch_payload_digest == dispatch_payload_digest(payload)
          conflict!("Payout details changed; check the bank account again")
        end

        payload
      end

      def require_resumable_claim!(payout, actor, source)
        return unless payout.submission_unknown?
        return if original_admission_enabled?(source) && payout.original_dispatch_ready? && payout.submitted_by_id == actor.id

        blocked!("submission_outcome_unknown")
      end

      def original_admission_enabled?(source)
        key_environment(source) == "test" && ENV.fetch(ORIGINAL_ADMISSION_SWITCH, nil) == "test"
      end

      def apply_payout!(payout, body)
        return payout unless matches_payout_response?(payout, body)
        id = body["id"]

        status = normalized_payout_status(body["status"])
        unless status
          payout.update!(razorpay_payout_id: id, failure_code: "unrecognized_status") if payout.submission_unknown?
          return payout
        end

        details = body["status_details"]
        description = details["description"] if details.is_a?(Hash)
        payout.observe_provider_status!(external_id: id, status:,
          failure_code: status == "failed" ? description.to_s.first(200).presence : nil)
        payout
      end

      def normalized_payout_status(status)
        case status
        when "initiated" then "processing"
        else status if status.in?(PAYOUT_STATUSES)
        end
      end

      def matches_payout_response?(payout, body)
        return false unless body.is_a?(Hash)
        id = body["id"]
        id.is_a?(String) && id.match?(/\Apout_[A-Za-z0-9]+\z/) && (payout.razorpay_payout_id.nil? || payout.razorpay_payout_id == id) &&
          body["amount"].is_a?(Integer) && body["amount"] == payout.amount_minor && body["currency"] == "INR" &&
          body["reference_id"] == payout.provider_reference && body["fund_account_id"] == payout.validated_fund_account_id &&
          body.fetch("entity", "payout") == "payout" && body.fetch("mode", "NEFT") == "NEFT" &&
          body.fetch("purpose", "salary") == "salary"
      end

      def refresh_validation!(payout, source)
        return payout unless payout.validation_id.present?

        details = IndiaReport.bank_details(payout.employment)
        blocked!("bank_details_changed") unless payout.bank_details_digest == MercurySetup.digest(details.sort.to_h)

        body = client(source).fetch_bank_validation(payout.validation_id)
        apply_validation!(payout, body, account_name: details["bank_account_name"], expected_id: payout.validation_id)
      end

      def refresh_payout!(payout, source)
        return payout if payout.pre_network_dispatch?
        return recover_unknown_payout!(payout, source) if payout.razorpay_payout_id.blank?

        apply_payout!(payout, client(source).fetch_bank_payout(payout.razorpay_payout_id))
      end

      def refresh_original_source_reversal!(payout, source)
        body = client(source).fetch_bank_payout(payout.razorpay_payout_id)
        if matches_payout_response?(payout, body) && body.values_at("entity", "mode", "purpose", "status") == %w[payout NEFT salary reversed] &&
            payout.source_matches?(source, account_number: body["debit_account_number"])
          return apply_payout!(payout, body)
        end

        blocked!("razorpay_payout_source_changed")
      rescue PaymentProviders::RazorpayClient::Error
        blocked!("razorpay_payout_source_changed")
      end

      def recover_unknown_payout!(payout, source)
        blocked!("submission_outcome_unknown") if payout.validated_fund_account_id.blank?

        result = client(source).find_bank_payouts(reference_id: payout.provider_reference, fund_account_id: payout.validated_fund_account_id)
        items = result["items"] if result.is_a?(Hash) && result["entity"] == "collection" && result["count"].eql?(1)
        blocked!("submission_outcome_unknown") unless items.is_a?(Array) && items.size == 1 && matches_recovered_payout?(payout, items.first)

        apply_payout!(payout, items.first)
      rescue PaymentProviders::RazorpayClient::Error
        blocked!("submission_outcome_unknown")
      end

      def matches_recovered_payout?(payout, body)
        matches_payout_response?(payout, body) && body.values_at("entity", "mode", "purpose") == %w[payout NEFT salary] &&
          normalized_payout_status(body["status"]).present?
      end

      def validation_payload(employment, details, source)
        {
          account_number: source.payout_account_number,
          fund_account: fund_account(employment, details)
        }
      end

      def payout_payload(payout, source)
        {
          account_number: source.payout_account_number, amount: payout.amount_minor, currency: "INR", mode: "NEFT",
          purpose: "salary", fund_account_id: payout.validated_fund_account_id,
          queue_if_low_balance: true, reference_id: payout.provider_reference, narration: "Salary"
        }
      end

      def fund_account(employment, details)
        contact = { name: details["bank_account_name"], email: employment.user.email, type: "employee", reference_id: "employment-#{employment.id}" }
        {
          account_type: "bank_account",
          bank_account: { name: details["bank_account_name"], ifsc: details["bank_ifsc"], account_number: details["bank_account_number"] },
          contact: contact.compact
        }
      end

      def names_match?(registered, account_name)
        normalized = normalize(registered)
        normalized.present? && normalized == normalize(account_name)
      end

      def normalize(value)
        value.to_s.unicode_normalize(:nfkc).gsub(/[^[:alnum:]]+/, " ").squeeze(" ").strip.upcase
      end

      def mutate(id, expected_digest)
        Entitlement.require!(@run.company_id)
        @run.with_lock do
          require_current_digest!(expected_digest)
          payout = open_payouts.lock.find(record_id(id, "payout_id_invalid"))
          yield payout
          payout
        end
      end

      def ensure_writable!(source)
        blocked!("razorpay_writes_disabled") unless writes_enabled?(source)
      end

      def ensure_configured!(source)
        blocked!("razorpayx_not_configured") unless source&.razorpay_configured?
        blocked!("razorpay_key_environment_unknown") unless key_environment(source)
        blocked!("razorpayx_account_missing") unless source.payout_account_number.to_s.match?(/\A\d{5,30}\z/)
        source
      end

      def require_source!(payout, source)
        blocked!("razorpay_payout_source_changed") unless payout.source_matches?(source)
      end

      def writes_enabled?(source)
        RazorpayWrites.enabled?(@run.company_id, key_environment(source))
      end

      def key_environment(source)
        RazorpayWrites.environment_for(source&.key_id)
      end

      def provider(include_disabled: false)
        scope = PaymentsProvider.where(company_id: @run.company_id, name: PaymentsProvider::RAZORPAY_PROVIDER)
        scope = scope.where(enabled: true) unless include_disabled
        scope.first
      end

      def client(source)
        PaymentProviders::RazorpayClient.new(provider: source)
      end

      def open_payout(employment_id)
        open_payouts.find_by(employment_id:)
      end

      def open_payouts
        PayrollRazorpayPayout.open.where(company_id: @run.company_id, payroll_run_id: @run.id)
      end

      def mask(number)
        digits = number.to_s
        return nil unless digits.match?(/\A\d{1,34}\z/)

        "••••#{digits.last(4)}"
      end

      def employment!(value)
        Employment.where(company_id: @run.company_id).find(record_id(value, "employment_id_invalid"))
      end

      def authorize!(actor)
        raise Workflow::NotAuthorized, "An active owner in this workspace is required" unless actor && @run.eligible_actor?(actor, "final") &&
          User.kept.exists?(id: actor.id, current_workspace_id: @run.company_id)
      end

      def require_current_digest!(digest)
        conflict!("Revision changed; reload before continuing") unless @run.current_revision&.digest == digest
      end

      def record_id(value, code)
        valid = value.is_a?(Integer) || (value.is_a?(String) && value.match?(/\A[1-9]\d{0,18}\z/))
        blocked!(code) unless valid && value.to_i.between?(1, 9_223_372_036_854_775_807)
        value.to_i
      end

      def blocked!(code)
        raise MercuryPayment::Blocked.new(code)
      end

      def conflict!(message)
        raise Workflow::Conflict, message, cause: nil
      end
  end
end
