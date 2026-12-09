# frozen_string_literal: true

module Payroll
  # Sends an approved USD consultant line through Mercury ACH.
  #
  # The request uses +request-send-money+ so dashboard approval stays in front of
  # the money movement. The payload is +paymentMethod: ach+ and does not include
  # an international-wire purpose or fee. INR wires stay on {MercuryPayment}.
  class MercuryUsdPayment
    Contract = PayrollProviders::MercuryContract
    LIVE_WRITES_SWITCH = "MIRU_PAYROLL_MERCURY_USD_LIVE_WRITES"
    PRE_NETWORK_SWITCH = "MIRU_PAYROLL_MERCURY_USD_PRE_NETWORK_SANDBOX"
    RECONCILABLE_REQUEST_STATUSES = %w[pendingApproval approved rejected].freeze
    MAX_RECOVERY_REQUEST_PAGES = 10
    RECOVERY_MARKER = /\A#{PayrollMercuryUsdPayout::RECOVERY_KEY_PATTERN}\z/
    REJECTION_HOLD_REASONS = %w[previous_approval_observed prior_transaction_observed].freeze
    REFRESH_STATUS_ATTRIBUTES = %w[request_status payout_status transaction_status provider_transaction_id failure_reason settled_at
      pto_reconciliation_required updated_at].freeze

    def initialize(run)
      @run = run
      @company_id = run.company_id
    end

    # Returns the USD lines on this run and any open ACH payout for each consultant.
    def review(actor: nil)
      Entitlement.require!(@company_id)
      can_manage = owner?(actor)
      { currency: @run.currency, can_manage:, writes_enabled: writes_enabled?, lines: lines.filter_map { |line| line_review(line, can_manage) } }
    end

    # Matches a Mercury recipient to the consultant's US bank profile and stores an unsent payout.
    #
    # The Mercury recipient lookup happens before the run lock.
    def link!(actor:, employment_id:, recipient_id:)
      authorize_owner!(actor)
      prepared_line!(find_employment(employment_id))
      source = connection
      recipient = read_recipient!(recipient_id, client: source.client)
      @run.with_lock do
        authorize_owner!(actor)
        employment = find_employment(employment_id)
        prepared = prepared_line!(employment)
        current = PayrollMercuryConnection.lock.find_by(company_id: @company_id)
        blocked!("connection_changed") unless same_verified_connection?(source, current)
        blocked!("recipient_mismatch") unless recipient_matches?(recipient, prepared.fetch(:details))
        previous_revision = release_replaceable!(employment.id, prepared)
        blocked!("payout_in_progress") if open_payout(employment.id)
        create_payout!(actor, employment, prepared, recipient, source: current, revision: previous_revision || @run.current_revision)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Workflow::Conflict, "An ACH payout is already open for this consultant"
    end

    def submit!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      ensure_unsubmitted!(payout)
      source = verified_connection!(payout)
      blocked!("mercury_writes_disabled") unless writes_enabled?(source)
      phased = pre_network_enabled?(payout)
      recipient = read_recipient!(payout.mercury_recipient_id, client: source.client) unless phased
      with_dispatch_lock(payout) do |writer|
        if phased
          require_dispatch_commit_boundary!(writer)
          recipient = read_recipient!(payout.mercury_recipient_id, client: source.client)
        end
        current = claim_dispatch!(actor, payout, source, recipient, phased:)
        current = admit_wire!(actor, payout, source, recipient, writer) if phased
        dispatch!(current.client, payout, writer:)
      end
    end

    def verify_pre_network!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      with_dispatch_lock(payout) do |writer|
        require_dispatch_commit_boundary!(writer)
        with_dispatch_rows(payout, actor) do |employment|
          source, = ensure_pre_network!(payout, employment)
          pre_network_verifier.generate(pre_network_receipt(payout, actor, source), expires_in: 10.minutes)
        end
      end
    end

    def resume_pre_network!(actor:, payout_id:, receipt:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      with_dispatch_lock(payout) do |writer|
        require_dispatch_commit_boundary!(writer)
        source = with_dispatch_rows(payout, actor) do |employment|
          current, = ensure_pre_network!(payout, employment)
          verify_pre_network_receipt!(receipt, payout, actor, current)
          current
        end
        recipient = read_recipient!(payout.mercury_recipient_id, client: source.client)
        current = admit_wire!(actor, payout, source, recipient, writer, receipt:)
        dispatch!(current.client, payout, writer:)
      end
    end

    def release!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      @run.with_lock do
        payout.lock!
        authorize_owner!(actor)
        blocked!("payout_not_releasable") unless explicitly_releasable?(payout)

        payout.update!(released_at: Time.current)
      end
      payout
    end

    def verify_rejection_and_release!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      with_dispatch_lock(payout) do
        ensure_rejected_release_candidate!(payout.reload)
        observed = payout.attributes
        hold_reason = rejection_release_hold(payout, verified_connection!(payout).client)
        apply_rejected_release!(payout, actor:, observed:, hold_reason:)
        blocked!("mercury_rejection_unverified") if hold_reason
      end
      payout
    rescue PayrollProviders::Error
      blocked!("mercury_rejection_unverified")
    end

    def reconcile!(actor:, payout_id:, request_id:, discover: false)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      if discover
        blocked!("request_id_invalid") unless request_id.nil?
      else
        blocked!("request_id_invalid") unless request_id.is_a?(String) && request_id.match?(PayrollMercuryConnection::UUID)
      end
      with_dispatch_lock(payout) do
        blocked!("mercury_recovery_unavailable") unless reconcilable?(payout.reload)
        client = verified_connection!(payout).client
        candidate = discover_request!(client, payout) if discover
        request_id = candidate.request_id if candidate
        request = read_recovery_request!(client, payout, request_id)
        bind_recovered_request!(payout, request, actor)
      end
      payout
    rescue PayrollProviders::Error
      blocked!("provider_status_unavailable")
    rescue ActiveRecord::RecordNotUnique
      blocked!("request_mismatch")
    end

    # Reads the approval request and, once approved, the transaction Mercury created for it.
    def refresh!(actor:, payout_id:)
      authorize_show!(actor)
      payout = find_payout(payout_id)
      with_payout_advisory_lock(payout, shared: true) { refresh_payout!(payout.reload, actor) }
    rescue PayrollProviders::MercuryClient::Rejected
      blocked!("mercury_rejected")
    rescue PayrollProviders::MercuryClient::Ambiguous, PayrollProviders::Error
      raise Workflow::Conflict, "Mercury's response was unclear. Refresh again before treating this payout as settled."
    end

    private

      def refresh_payout!(payout, actor)
        blocked!("submission_uncertain") if payout.request_conflicted?
        blocked!("request_missing") if payout.provider_request_id.blank?
        return refresh_historical!(payout, actor:) if historical_source_changed?(payout)

        client = verified_connection!(payout).client
        request = parse_approval_request(client.send_money_request(payout.provider_request_id), payout)
        apply_request!(payout, request)
        if payout.payout_status == "approved" || payout.request_status != "pendingApproval" || payout.transaction_status.present?
          apply_transaction!(payout, client)
        end
        payout.reload
      end

      def historical_source_changed?(payout)
        historical_payout?(payout) && PayrollMercuryConnection.where(company_id: @company_id, environment: payout.environment)
          .where.not(source_account_id: payout.source_account_id).exists?
      end

      def historical_payout?(payout)
        payout.released_at.nil? && !payout.request_conflicted? && payout.settled_at.present? &&
          payout.provider_request_id.present? && payout.provider_transaction_id.present? &&
          payout.payout_status == payout.transaction_status && payout.transaction_status.in?(%w[sent reversed])
      end

      def refresh_historical!(payout, actor:)
        PayrollMercuryConnection.with_settings_lock(@company_id) do
          source = PayrollMercuryConnection.find_by(company_id: @company_id)
          blocked!("connection_missing") unless source&.read_verified?
          blocked!("connection_changed") unless source.environment == payout.reload.environment
          historical_read_failed! unless historical_payout?(payout)

          observed = payout.attributes
          transaction = historical_transaction!(payout, source.client)
          authorize_show!(actor)
          apply_matching_transaction!(payout, transaction, observed) if transaction.status == "reversed"
          verify_historical_result!(payout.reload, transaction, observed)
          payout
        end
      rescue PayrollProviders::Error
        historical_read_failed!
      end

      def historical_transaction!(payout, client)
        request = Contract.send_money_request(client.send_money_request(payout.provider_request_id))
        unless request.request_id == payout.provider_request_id && request.status == "approved" && request_matches?(request, payout)
          historical_read_failed!
        end

        entries, total = Contract.transactions(client.request_transactions(account_id: payout.source_account_id,
          request_id: payout.provider_request_id, start: payout.created_at - 1.day))
        historical_read_failed! unless total == entries.size

        matching = entries.select { |entry| original_request_debit?(entry, payout) || entry.id == payout.provider_transaction_id }
        transaction = matching.first
        unless matching.one? && original_request_debit?(transaction, payout) && transaction.id == payout.provider_transaction_id &&
            transaction.amount_minor == -payout.amount_minor && transaction.status.in?(%w[sent reversed])
          historical_read_failed!
        end
        transaction
      end

      def original_request_debit?(transaction, payout)
        transaction.request_id == payout.provider_request_id && transaction.account_id == payout.source_account_id &&
          transaction.kind == Contract::OUTGOING_KIND
      end

      def verify_historical_result!(payout, transaction, observed)
        unless historical_payout?(payout) && payout.transaction_status == transaction.status &&
            payout.settled_at == observed.fetch("settled_at") && payout.provider_transaction_id == transaction.id &&
            payout.attributes.except(*REFRESH_STATUS_ATTRIBUTES) == observed.except(*REFRESH_STATUS_ATTRIBUTES)
          historical_read_failed!
        end
      end

      def historical_read_failed!
        raise Workflow::Conflict, "Mercury could not verify the original ACH payout. Check access to its original funding account and refresh."
      end

      def lines
        @run.current_revision&.payroll_payload&.fetch("lines", []) || []
      end

      def line_review(line, can_manage)
        return unless line["pay_type"] == "consultant" && line["currency"] == "USD"

        employment = Employment.find_by(id: line["employment_id"], company_id: @company_id)
        return unless employment

        details = us_details(employment)
        payout = open_payout(employment.id)
        blockers = line_blockers(employment, line, details)
        {
          "employment_id" => employment.id, "name" => employment.user.full_name,
          "amount_minor" => line.dig("amounts", "net_minor"), "account_mask" => details["bank_account_number"].to_s.last(4),
          "blockers" => blockers, "payout" => payout && payout_json(payout, employment:, can_manage:, details:)
        }
      end

      def payout_json(payout, employment:, can_manage:, details:)
        status = if payout.request_conflicted?
          "reconciliation_required"
        elsif payout.pre_network_dispatch?
          "held_before_sending"
        elsif submission_uncertain?(payout)
          "submission_uncertain"
        else
          payout.payout_status
        end
        payout.slice("id", "request_status", "transaction_status", "amount_minor", "account_mask",
          "provider_request_id", "failure_reason", "pto_reconciliation_required").merge("payout_status" => status, "settled" => payout.settled?,
            "can_release" => can_manage && explicitly_releasable?(payout),
            "can_verify_rejection" => can_manage && rejected_release_candidate?(payout),
            "can_verify_undispatched" => can_manage && pre_network_ready?(payout, employment),
            "can_reconcile" => can_manage && reconcilable?(payout), "can_relink" => can_manage && replaceable?(payout, details))
      end

      def pre_network_ready?(payout, employment)
        return false unless pre_network_candidate?(payout)

        ensure_pre_network!(payout, employment, lock_source: false)
        true
      rescue MercuryPayment::Blocked
        false
      end

      def prepared_line!(employment)
        blocked!("run_not_usd") unless @run.currency == "USD"
        blocked!("run_not_approved") unless Workflow.new(@run).status == "approved"
        blocked!("connection_missing") unless connection&.read_verified?
        line = lines.find { |entry| entry["employment_id"] == employment.id && entry["pay_type"] == "consultant" && entry["currency"] == "USD" }
        blocked!("line_not_in_revision") unless line
        details = us_details(employment)
        blocked!("bank_profile_incomplete") unless MercuryUsd.bank_complete?(details)
        terms = employment.consultant_compensations.find_by(id: line.dig("preparation", "terms_id"))
        blocked!("funding_not_us_mercury") unless terms&.payment_source == "us_mercury"
        net = line.dig("amounts", "net_minor")
        blocked!("invalid_net_amount") unless net.is_a?(Integer) && net.positive?
        ensure_no_other_payment!(employment)
        { line:, details:, terms:, net: }
      end

      def ensure_no_other_payment!(employment)
        blocked!("split_not_supported") if PayrollSplitArrangement.current_for(employment)&.active?
        blocked!("india_handoff_open") if PayrollIndiaHandoff.active.exists?(company_id: @company_id, payroll_run_id: @run.id, employment_id: employment.id)
        blocked!("mercury_wire_open") if PayrollPaymentGroup.where(company_id: @company_id, payroll_run_id: @run.id, employment_id: employment.id).any? { |group| group.in_flight_legs.exists? }
      end

      def ensure_unsubmitted!(payout)
        blocked!("submission_uncertain") if submission_uncertain?(payout)
        unless payout.payout_status == "unsent" && payout.provider_request_id.blank? && payout.released_at.nil? && payout.dispatch_phase.nil?
          blocked!("payout_not_unsent")
        end
      end

      def submission_uncertain?(payout)
        payout.submission_unconfirmed? || (
          payout.payout_status == "unsent" && payout.released_at.nil? && payout.provider_request_id.blank? &&
            !payout.idempotency_key.match?(RECOVERY_MARKER)
        )
      end

      def dispatch_line!(payout, employment, current)
        blocked!("mercury_writes_disabled") unless writes_enabled?(current)
        prepared = prepared_line!(employment)
        blocked!("bank_details_changed") unless payout.bank_details_digest == MercuryUsd.bank_digest(prepared.fetch(:details))
        blocked!("amount_changed") unless payout.amount_minor == prepared.fetch(:net)
        prepared
      end

      def verify_dispatch_recipient!(payout, recipient, prepared)
        unless payout.recipient_digest == recipient_digest(recipient) && recipient_matches?(recipient, prepared.fetch(:details))
          blocked!("recipient_mismatch")
        end
      end

      def with_dispatch_rows(payout, actor)
        @run.with_lock do
          payout.lock!
          authorize_owner!(actor)
          employment = payout.employment
          employment.with_lock { yield employment }
        end
      end

      def claim_dispatch!(actor, payout, source, recipient, phased:)
        with_dispatch_rows(payout, actor) do |employment|
          ensure_unsubmitted!(payout)
          current = verified_connection!(payout, lock: true)
          blocked!("connection_changed") unless same_verified_connection?(source, current)
          prepared = dispatch_line!(payout, employment, current)
          verify_dispatch_recipient!(payout, recipient, prepared)
          claim = { submitted_by: actor, submitted_at: Time.current }
          if phased
            verify_original_line!(payout, prepared)
            claim[:dispatch_phase] = PayrollMercuryUsdPayout::PRE_NETWORK_PHASE
            claim[:dispatch_fingerprint] = dispatch_fingerprint(payout, current)
          end
          payout.update!(**claim)
          current
        end
      end

      def admit_wire!(actor, payout, source, recipient, writer, receipt: nil)
        require_dispatch_commit_boundary!(writer)
        current = with_dispatch_rows(payout, actor) do |employment|
          current, prepared = ensure_pre_network!(payout, employment)
          blocked!("connection_changed") unless same_verified_connection?(source, current)
          verify_pre_network_receipt!(receipt, payout, actor, current) unless receipt.nil?
          verify_dispatch_recipient!(payout, recipient, prepared)
          payout.update!(dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE)
          current
        end
        require_dispatch_commit_boundary!(writer)
        current
      end

      def ensure_pre_network!(payout, employment, lock_source: true)
        blocked!("pre_network_dispatch_unavailable") unless pre_network_candidate?(payout)

        source = verified_connection!(payout, lock: lock_source)
        prepared = dispatch_line!(payout, employment, source)
        verify_original_line!(payout, prepared)
        blocked!("pre_network_dispatch_changed") unless payout.dispatch_fingerprint == dispatch_fingerprint(payout, source)
        [source, prepared]
      end

      def verify_original_line!(payout, prepared)
        unless payout.consultant_compensation_id == prepared.fetch(:terms).id &&
            payout.line_digest == IndiaHandoff.line_digest(prepared.fetch(:line))
          blocked!("pre_network_dispatch_changed")
        end
      end

      def pre_network_enabled?(payout)
        payout.environment == "sandbox" && ENV[PRE_NETWORK_SWITCH] == "1"
      end

      def pre_network_candidate?(payout)
        pre_network_enabled?(payout) && payout.pre_network_dispatch? && payout.idempotency_key.match?(RECOVERY_MARKER)
      end

      def dispatch_fingerprint(payout, source)
        Digest::SHA256.hexdigest(JSON.generate([
          payout.company_id, payout.payroll_run_id, payout.payroll_revision_id, payout.id, payout.employment_id,
          payout.line_digest, payout.bank_details_digest, payout.recipient_digest, payout.environment, payout.source_account_id,
          source.id, source.credential_version, payout.amount_minor, ach_body(payout)
        ]))
      end

      def pre_network_receipt(payout, actor, source)
        [actor.id, payout.id, payout.submitted_by_id, payout.submitted_at.iso8601(6), payout.dispatch_phase, dispatch_fingerprint(payout, source)]
      end

      def pre_network_verifier
        Rails.application.message_verifier("payroll_mercury_ach_pre_network_resume")
      end

      def verify_pre_network_receipt!(receipt, payout, actor, source)
        unless receipt.is_a?(String) && pre_network_verifier.verified(receipt) == pre_network_receipt(payout, actor, source)
          blocked!("pre_network_receipt_invalid")
        end
      end

      def require_dispatch_commit_boundary!(writer)
        unless writer.open_transactions.zero? && !writer.transaction_open? && writer.raw_connection.transaction_status == PG::PQTRANS_IDLE
          blocked!("dispatch_transaction_open")
        end
      end

      def with_dispatch_lock(payout)
        with_payout_advisory_lock(payout) do |writer|
          PayrollMercuryConnection.with_settings_lock(@company_id) { yield writer }
        end
      end

      def with_payout_advisory_lock(payout, shared: false)
        lock_id = Digest::SHA256.digest("payroll:mercury-ach-dispatch:#{payout.id}").unpack1("q>")
        lock_suffix = shared ? "_shared" : ""
        PayrollMercuryUsdPayout.connection_pool.with_connection do |connection|
          blocked!("submission_uncertain") unless connection.select_value("SELECT pg_try_advisory_lock#{lock_suffix}(#{lock_id})")

          begin
            yield connection
          ensure
            connection.execute("SELECT pg_advisory_unlock#{lock_suffix}(#{lock_id})")
          end
        end
      end

      def rejection_release_hold(payout, client)
        value = client.send_money_request(payout.provider_request_id)
        request = parse_approval_request(value, payout)
        blocked!("mercury_rejection_unverified") unless request.request_id == payout.provider_request_id && recovery_matches?(request, payout)
        return "previous_approval_observed" if request.status == "approved" || request.approval_observed

        blocked!("mercury_rejection_unverified") unless request.status == "rejected"
        reviews = Contract.approval_review_statuses(value, created_at: request.created_at)
        blocked!("mercury_rejection_unverified") unless reviews.any? && reviews.all?("rejected")

        value = request_transaction_readback(client, payout)
        return "prior_transaction_observed" if Contract.request_transaction_present?(value, request_id: request.request_id, account_id: request.account_id)

        entries, total = Contract.transactions(value)
        blocked!("mercury_rejection_unverified") unless total.zero? && entries.empty?
        nil
      end

      def apply_rejected_release!(payout, actor:, observed:, hold_reason:)
        @run.with_lock do
          payout.lock!
          authorize_owner!(actor)
          blocked!("mercury_rejection_unverified") unless payout.attributes == observed
          ensure_rejected_release_candidate!(payout)
          if hold_reason
            payout.update!(failure_reason: hold_reason)
          else
            payout.update!(released_at: Time.current)
          end
        end
      end

      def same_verified_connection?(source, current)
        current&.read_verified? && source.id == current.id && source.credential_version == current.credential_version &&
          PayrollMercuryConnection::VERSIONED_FIELDS.all? { |field| source.public_send(field) == current.public_send(field) }
      end

      def create_payout!(actor, employment, prepared, recipient, source:, revision:)
        PayrollMercuryUsdPayout.create!(
          company_id: @company_id, payroll_run: @run, payroll_revision: revision, employment:,
          consultant_compensation: prepared.fetch(:terms), prepared_by: actor, amount_minor: prepared.fetch(:net),
          environment: source.environment, source_account_id: source.source_account_id,
          mercury_recipient_id: recipient.id, idempotency_key: "ach-#{SecureRandom.hex(16)}",
          account_mask: prepared.dig(:details, "bank_account_number").last(4),
          bank_details_digest: MercuryUsd.bank_digest(prepared.fetch(:details)),
          recipient_digest: recipient_digest(recipient),
          line_digest: IndiaHandoff.line_digest(prepared.fetch(:line))
        )
      end

      def dispatch!(client, payout, writer:)
        if payout.dispatch_phase
          blocked!("pre_network_dispatch_unavailable") unless pre_network_enabled?(payout) && payout.dispatch_phase == PayrollMercuryUsdPayout::WIRE_PHASE
          require_dispatch_commit_boundary!(writer)
        end
        response = client.create_send_money_request(account_id: payout.source_account_id, amount_minor: payout.amount_minor, body: ach_body(payout))
        request = parse_approval_request(response, payout)

        record_dispatch_result!(payout, request)
        payout
      rescue PayrollProviders::MercuryClient::WritesDisabled
        payout.with_lock do
          payout.update!(submitted_by: nil, submitted_at: nil) if payout.dispatch_phase.nil? && payout.submission_unconfirmed?
        end
        blocked!("mercury_writes_disabled")
      rescue PayrollProviders::MercuryClient::Rejected
        raise Workflow::Conflict, "The ACH submission is on hold. Confirm the request in Mercury before starting another payout." if payout.dispatch_phase

        payout.with_lock do
          payout.update!(submitted_by: nil, submitted_at: nil) if payout.submission_unconfirmed?
        end
        blocked!("mercury_rejected")
      rescue PayrollProviders::Error
        raise Workflow::Conflict, "The ACH submission is on hold. Confirm the request in Mercury before starting another payout."
      rescue ActiveRecord::RecordNotUnique
        blocked!("submission_uncertain")
      end

      def record_dispatch_result!(payout, request)
        conflict = @run.with_lock do
          payout.lock!
          matches = request_matches?(request, payout)
          if matches && payout.submission_unconfirmed? && payout.released_at.nil?
            record_accepted_request!(payout, request)
            false
          elsif !matches || payout.provider_request_id != request.request_id
            payout.update!(failure_reason: "provider_request_conflict") if payout.provider_request_id.present?
            true
          end
        end
        blocked!("submission_uncertain") if conflict
      end

      def ach_body(payout)
        note = payout.idempotency_key.match?(RECOVERY_MARKER) ? payout.idempotency_key : "Consultant payroll #{@run.period.strftime('%Y-%m')}"
        { "recipientId" => payout.mercury_recipient_id, "paymentMethod" => "ach", "idempotencyKey" => payout.idempotency_key,
          "note" => note }
      end

      def reconcilable?(payout)
        payout.released_at.nil? && payout.submission_unconfirmed? && !payout.pre_network_dispatch? &&
          payout.submitted_at.present? && payout.idempotency_key.match?(RECOVERY_MARKER)
      end

      def parse_approval_request(value, payout)
        Contract.send_money_request(value, observe_reviews: payout.environment == "sandbox")
      end

      def discover_request!(client, payout)
        matches = []
        cursors = []
        MAX_RECOVERY_REQUEST_PAGES.times do
          value = client.send_money_requests(account_id: payout.source_account_id, start_after: cursors.last)
          requests, cursor = recovery_page(payout, value)
          matches.concat(requests.select { |request| recovery_matches?(request, payout) })
          unless cursor
            blocked!("mercury_recovery_no_unique_match") unless matches.one?
            return matches.first
          end
          blocked!("mercury_recovery_incomplete") if cursors.include?(cursor)
          cursors << cursor
        end
        blocked!("mercury_recovery_incomplete")
      end

      def recovery_page(payout, value)
        entries = value["requests"] if value.is_a?(Hash)
        retain_recovered_approval!(payout, entries) if entries.is_a?(Array)
        Contract.send_money_requests(value, observe_reviews: payout.environment == "sandbox")
      end

      def read_recovery_request!(client, payout, request_id)
        response = client.send_money_request(request_id)
        retain_recovered_approval!(payout, [response], request_id:)
        request = parse_approval_request(response, payout)
        blocked!("request_mismatch") unless request.request_id == request_id
        request
      end

      def retain_recovered_approval!(payout, responses, request_id: nil)
        return unless responses.any? { |response| observed_recovery_approval?(payout, response, request_id) }

        payout.with_lock do
          payout.update!(failure_reason: "previous_approval_observed") if reconcilable?(payout) && payout.failure_reason.nil?
        end
      end

      def observed_recovery_approval?(payout, response, request_id)
        return false unless response.is_a?(Hash) && response["memo"] == payout.idempotency_key
        return false if request_id && response["requestId"] != request_id

        observation = parse_approval_request(response.except("scheduledSendDate", "numberOfApproversRequired", "requesterMayApprove"), payout)
        recovery_matches?(observation, payout) && (observation.status == "approved" || observation.approval_observed)
      rescue PayrollProviders::MercuryClient::Malformed
        false
      end

      def bind_recovered_request!(payout, request, actor)
        @run.with_lock do
          payout.lock!
          authorize_owner!(actor)
          blocked!("request_mismatch") unless recovery_matches?(request, payout)
          next if payout.provider_request_id == request.request_id && payout.released_at.nil?

          blocked!("mercury_recovery_unavailable") unless reconcilable?(payout)
          blocked!("mercury_recovery_terminal") unless request.status.in?(RECONCILABLE_REQUEST_STATUSES)
          verified_connection!(payout)
          record_accepted_request!(payout, request)
        end
      end

      def recovery_matches?(request, payout)
        payout.submitted_at.present? && request.created_at >= payout.submitted_at - 5.minutes &&
          request.memo == payout.idempotency_key && request_matches?(request, payout)
      end

      def record_accepted_request!(payout, request)
        reason = payout.failure_reason.presence_in(REJECTION_HOLD_REASONS)
        reason ||= "previous_approval_observed" if request.approval_observed
        phase = payout.dispatch_phase
        phase = PayrollMercuryUsdPayout::WIRE_PHASE if phase == PayrollMercuryUsdPayout::PRE_NETWORK_PHASE
        payout.update!(provider_request_id: request.request_id, request_status: request.status,
          payout_status: status_for(request.status), failure_reason: reason, dispatch_phase: phase)
      end

      def apply_request!(payout, request)
        status = request.status
        payout.with_lock do
          blocked!("submission_uncertain") if payout.request_conflicted?
          blocked!("request_mismatch") unless payout.released_at.nil? && request.request_id == payout.provider_request_id && request_matches?(request, payout)

          approved_after_rejection = payout.request_status == "rejected" && status == "approved"
          if rejection_evidence_missing?(payout) && (request.approval_observed || approved_after_rejection)
            payout.update!(failure_reason: "previous_approval_observed")
          end
          next if payout.request_status.in?(%w[rejected cancelled])
          next if payout.request_status == "approved" && status == "pendingApproval"

          if payout.transaction_status.present? || payout.payout_status == "approved"
            payout.update!(request_status: status)
          else
            reason = payout.failure_reason
            reason = status if status.in?(%w[rejected cancelled]) && !REJECTION_HOLD_REASONS.include?(reason)
            payout.update!(request_status: status, payout_status: status_for(status), failure_reason: reason)
          end
        end
      end

      def apply_transaction!(payout, client)
        observed = payout.attributes
        value = request_transaction_readback(client, payout)
        observed = retain_transaction_evidence!(payout, value, observed)
        entries, total = Contract.transactions(value)
        return unless total == entries.size
        matches = entries.select do |entry|
          entry.request_id == payout.provider_request_id && entry.account_id == payout.source_account_id &&
            entry.kind == Contract::OUTGOING_KIND && entry.amount_minor == -payout.amount_minor
        end
        return unless matches.one?

        apply_matching_transaction!(payout, matches.first, observed)
      end

      def request_transaction_readback(client, payout)
        client.request_transactions(account_id: payout.source_account_id, request_id: payout.provider_request_id, start: payout.created_at - 1.day)
      end

      def retain_transaction_evidence!(payout, value, observed)
        request_id = observed.fetch("provider_request_id")
        account_id = observed.fetch("source_account_id")
        return observed unless rejection_evidence_missing?(payout) &&
          Contract.request_transaction_present?(value, request_id:, account_id:)

        payout.with_lock do
          next observed unless rejection_evidence_missing?(payout) &&
            payout.provider_request_id == request_id && payout.source_account_id == account_id

          same_observation = payout.attributes == observed
          payout.update!(failure_reason: "prior_transaction_observed")
          same_observation ? payout.attributes : observed
        end
      end

      def apply_matching_transaction!(payout, transaction, observed)
        status = transaction.status
        @run.with_lock do
          payout.lock!
          unless applicable_transaction_observation?(payout, transaction, observed)
            if status.in?(%w[sent reversed])
              raise Workflow::Conflict, "Mercury's transaction could not be matched to the current payout. Refresh again before treating this payout as settled."
            end
            next
          end
          next if payout.transaction_status == "reversed" && status != "reversed"
          next if payout.transaction_status == "sent" && !status.in?(%w[sent reversed])

          unless (payout.credit_confirmed? && status == "sent") || payout.transaction_status == "reversed"
            settled_at = payout.settled_at || (Time.current if status == "sent")
            payout.update!(transaction_status: status, provider_transaction_id: transaction.id, failure_reason: transaction.failure_reason,
              payout_status: status.in?(PayrollMercuryUsdPayout::STATUSES) ? status : payout.payout_status, settled_at:)
          end
          reconcile_pto!(payout) if payout.credit_confirmed? || status == "reversed"
        end
      end

      def applicable_transaction_observation?(payout, transaction, observed)
        return false if payout.released_at.present? || payout.request_conflicted?
        return false if payout.provider_transaction_id.present? && payout.provider_transaction_id != transaction.id

        current = payout.attributes
        return true if current == observed
        return false unless payout.provider_transaction_id == transaction.id
        return false if observed["provider_transaction_id"].present? && observed["provider_transaction_id"] != transaction.id
        return false unless current.except(*REFRESH_STATUS_ATTRIBUTES) == observed.except(*REFRESH_STATUS_ATTRIBUTES)
        return true if payout.transaction_status == "reversed"

        payout.transaction_status.in?(%w[pending blocked sent]) && transaction.status.in?(%w[sent reversed])
      end

      def reconcile_pto!(payout)
        requires_review = !write_pto_result(payout)
        if payout.pto_reconciliation_required? != requires_review
          payout.update!(pto_reconciliation_required: requires_review)
        end
      end

      def write_pto_result(payout)
        PayrollPtoRecovery.transaction(requires_new: true) do
          if payout.credit_confirmed?
            PtoRecovery.settle!(@run, payout.employment_id)
            true
          else
            payout.employment.with_lock do
              PtoRecovery.returned!(@run, payout.employment_id, ach_payout: payout)
              !PtoRecovery.reservations(@run).exists?(employment_id: payout.employment_id)
            end
          end
        end
      rescue Workflow::Conflict, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid, ActiveRecord::StatementInvalid
        false
      end

      def request_matches?(request, payout)
        request.account_id == payout.source_account_id && request.recipient_id == payout.mercury_recipient_id &&
          request.payment_method == "ach" && request.amount_minor == payout.amount_minor
      end

      def status_for(request_status)
        { "pendingApproval" => "pending_approval", "approved" => "approved", "rejected" => "rejected", "cancelled" => "cancelled" }.fetch(request_status)
      end

      def read_recipient!(recipient_id, client:)
        blocked!("recipient_id_invalid") unless recipient_id.is_a?(String) && recipient_id.match?(PayrollMercuryConnection::UUID)

        recipient = Contract.ach_recipient(client.recipient(recipient_id))
        blocked!("recipient_mismatch") unless recipient.id == recipient_id
        recipient
      rescue PayrollProviders::MercuryClient::Malformed
        blocked!("recipient_mismatch")
      rescue PayrollProviders::Error
        blocked!("recipient_check_failed")
      end

      def recipient_matches?(recipient, details)
        recipient.status == "active" && compact(recipient.account_number) == compact(details["bank_account_number"]) &&
          compact(recipient.routing_number) == compact(details["bank_routing_number"]) &&
          recipient.name.to_s.squish.casecmp?(details["bank_account_name"].to_s.squish) &&
          account_type_matches?(recipient.account_type, details["bank_account_type"])
      end

      def recipient_digest(recipient)
        MercurySetup.digest(recipient.to_h.transform_keys(&:to_s).sort.to_h)
      end

      def account_type_matches?(provider, stored)
        suffix = stored == "checking" ? "checking" : "savings"
        provider.to_s.downcase.end_with?(suffix)
      end

      def compact(value)
        value.to_s.gsub(/\s+/, "")
      end

      def us_details(employment)
        (employment.employee_record&.private_details || {}).slice(*MercuryUsd::FIELDS).compact_blank
      end

      def line_blockers(employment, line, details)
        codes = []
        codes << "run_not_approved" unless Workflow.new(@run).status == "approved"
        codes << "connection_missing" unless connection&.read_verified?
        codes << "bank_profile_incomplete" unless MercuryUsd.bank_complete?(details)
        codes << "funding_not_us_mercury" unless employment.consultant_compensations.find_by(id: line.dig("preparation", "terms_id"))&.payment_source == "us_mercury"
        codes << "invalid_net_amount" unless line.dig("amounts", "net_minor").is_a?(Integer) && line.dig("amounts", "net_minor").positive?
        codes
      end

      def release_replaceable!(employment_id, prepared)
        payout = open_payout(employment_id)
        payout&.with_lock do
          next unless replaceable?(payout, prepared.fetch(:details)) &&
            payout.line_digest == IndiaHandoff.line_digest(prepared.fetch(:line))

          payout.update!(released_at: Time.current)
          payout.payroll_revision
        end
      end

      def replaceable?(payout, details)
        releasable?(payout) && payout.bank_details_digest != MercuryUsd.bank_digest(details)
      end

      def releasable?(payout)
        payout.idempotency_key.match?(RECOVERY_MARKER) && payout.dispatch_phase.nil? &&
          payout.payout_status == "unsent" && payout.released_at.nil? && !payout.pto_reconciliation_required? &&
          payout.submitted_at.nil? && payout.submitted_by_id.nil? &&
          payout.provider_request_id.nil? && payout.provider_transaction_id.nil? &&
          payout.request_status.nil? && payout.transaction_status.nil? && payout.settled_at.nil? && payout.failure_reason.nil?
      end

      def explicitly_releasable?(payout)
        releasable?(payout) || (payout.pre_network_dispatch? && payout.idempotency_key.match?(RECOVERY_MARKER) &&
          payout.dispatch_fingerprint.match?(/\A[0-9a-f]{64}\z/) && !settlement_history?(payout))
      end

      def rejected_release_candidate?(payout)
        pre_network_enabled?(payout) && rejection_evidence_missing?(payout) &&
          payout.payout_status == "rejected" && payout.request_status == "rejected" &&
          payout.transaction_status.nil? && payout.settled_at.nil? && !payout.pto_reconciliation_required?
      end

      def rejection_evidence_missing?(payout)
        payout.environment == "sandbox" && payout.released_at.nil? && payout.idempotency_key.match?(RECOVERY_MARKER) &&
          payout.provider_request_id.present? && payout.provider_transaction_id.nil? &&
          payout.submitted_at.present? && payout.submitted_by_id.present? && payout.failure_reason.in?([nil, "rejected"]) &&
          payout.payout_status.in?(%w[pending_approval rejected])
      end

      def ensure_rejected_release_candidate!(payout)
        blocked!("mercury_rejection_unverified") unless rejected_release_candidate?(payout) && !settlement_history?(payout)
      end

      def settlement_history?(payout)
        identity = { company_id: @company_id, payroll_run_id: @run.id, employment_id: payout.employment_id }
        PayrollConsultantInvoice.exists?(identity) || PayrollPtoRecovery.heads.exists?(identity.merge(kind: %w[settled returned_review]))
      end

      def open_payout(employment_id)
        PayrollMercuryUsdPayout.open.find_by(company_id: @company_id, payroll_run_id: @run.id, employment_id:)
      end

      def find_payout(id)
        PayrollMercuryUsdPayout.where(company_id: @company_id, payroll_run_id: @run.id).find(id)
      end

      def find_employment(id)
        @run.company.employments.kept.find(id)
      end

      def connection
        return @connection if defined?(@connection)

        @connection = PayrollMercuryConnection.find_by(company_id: @company_id)
      end

      def verified_connection!(payout, lock: false)
        source = PayrollMercuryConnection.lock(lock).find_by(company_id: @company_id)
        blocked!("connection_missing") unless source&.read_verified?
        blocked!("connection_changed") unless source.environment == payout.environment && source.source_account_id == payout.source_account_id
        source
      end

      def writes_enabled?(source = connection)
        return false unless source && MercuryWrites.enabled?(@company_id, source.environment)

        source.environment != "live" || ENV[LIVE_WRITES_SWITCH] == "1"
      end

      def authorize_owner!(actor)
        raise Workflow::NotAuthorized, "An active owner in this workspace is required" unless owner?(actor)
      end

      def owner?(actor)
        actor.present? && @run.eligible_actor?(actor, "final") && User.kept.exists?(id: actor.id, current_workspace_id: @company_id)
      end

      def authorize_show!(actor)
        raise Workflow::NotAuthorized, "An owner or the assigned accounts reviewer is required" unless PayrollRunPolicy.new(actor, @run).show?
      end

      def blocked!(code)
        raise MercuryPayment::Blocked, code
      end
  end
end
