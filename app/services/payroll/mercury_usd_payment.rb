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
    RECONCILABLE_REQUEST_STATUSES = %w[pendingApproval approved].freeze
    MAX_RECOVERY_REQUEST_PAGES = 10
    RECOVERY_MARKER = /\A#{PayrollMercuryUsdPayout::RECOVERY_KEY_PATTERN}\z/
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
      recipient = read_recipient!(payout.mercury_recipient_id, client: source.client)
      with_dispatch_lock(payout) do
        current = claim_dispatch!(actor, payout, source, recipient)
        dispatch!(current.client, payout)
      end
    end

    def release!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      @run.with_lock do
        payout.lock!
        authorize_owner!(actor)
        blocked!("payout_not_releasable") unless releasable?(payout)

        payout.update!(released_at: Time.current)
      end
      payout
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
        request_id = discover_request_id!(client, payout) if discover
        request = Contract.send_money_request(client.send_money_request(request_id))
        blocked!("request_mismatch") unless request.request_id == request_id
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
      blocked!("submission_uncertain") if payout.request_conflicted?
      blocked!("request_missing") if payout.provider_request_id.blank?
      return refresh_historical!(payout, actor:) if historical_source_changed?(payout)

      client = verified_connection!(payout).client
      request = Contract.send_money_request(client.send_money_request(payout.provider_request_id))
      apply_request!(payout, request)
      if payout.payout_status == "approved" || payout.request_status != "pendingApproval" || payout.transaction_status.present?
        apply_transaction!(payout, client)
      end
      payout.reload
    rescue PayrollProviders::MercuryClient::Rejected
      blocked!("mercury_rejected")
    rescue PayrollProviders::MercuryClient::Ambiguous, PayrollProviders::Error
      raise Workflow::Conflict, "Mercury's response was unclear. Refresh again before treating this payout as settled."
    end

    private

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
          "blockers" => blockers, "payout" => payout && payout_json(payout, can_manage:, details:)
        }
      end

      def payout_json(payout, can_manage:, details:)
        status = submission_uncertain?(payout) ? "submission_uncertain" : payout.payout_status
        status = "reconciliation_required" if payout.request_conflicted?
        payout.slice("id", "request_status", "transaction_status", "amount_minor", "account_mask",
          "provider_request_id", "failure_reason", "pto_reconciliation_required").merge("payout_status" => status, "settled" => payout.settled?,
            "can_release" => can_manage && releasable?(payout),
            "can_reconcile" => can_manage && reconcilable?(payout), "can_relink" => can_manage && replaceable?(payout, details))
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
        blocked!("payout_not_unsent") unless payout.payout_status == "unsent" && payout.provider_request_id.blank? && payout.released_at.nil?
      end

      def submission_uncertain?(payout)
        payout.submission_unconfirmed? || (
          payout.payout_status == "unsent" && payout.released_at.nil? && payout.provider_request_id.blank? &&
            !payout.idempotency_key.match?(RECOVERY_MARKER)
        )
      end

      def ensure_submittable!(payout, source, recipient, employment:)
        ensure_unsubmitted!(payout)
        current = verified_connection!(payout, lock: true)
        blocked!("connection_changed") unless same_verified_connection?(source, current)
        blocked!("mercury_writes_disabled") unless writes_enabled?(current)
        prepared = prepared_line!(employment)
        blocked!("bank_details_changed") unless payout.bank_details_digest == MercuryUsd.bank_digest(prepared.fetch(:details))
        blocked!("recipient_mismatch") unless payout.recipient_digest == recipient_digest(recipient) && recipient_matches?(recipient, prepared.fetch(:details))
        blocked!("amount_changed") unless payout.amount_minor == prepared.fetch(:net)
        current
      end

      def claim_dispatch!(actor, payout, source, recipient)
        @run.with_lock do
          payout.lock!
          authorize_owner!(actor)
          employment = payout.employment
          employment.with_lock do
            current = ensure_submittable!(payout, source, recipient, employment:)
            payout.update!(submitted_by: actor, submitted_at: Time.current)
            current
          end
        end
      end

      def with_dispatch_lock(payout, &block)
        lock_id = Digest::SHA256.digest("payroll:mercury-ach-dispatch:#{payout.id}").unpack1("q>")
        PayrollMercuryUsdPayout.connection_pool.with_connection do |connection|
          blocked!("submission_uncertain") unless connection.select_value("SELECT pg_try_advisory_lock(#{lock_id})")

          begin
            PayrollMercuryConnection.with_settings_lock(@company_id, &block)
          ensure
            connection.execute("SELECT pg_advisory_unlock(#{lock_id})")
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

      def dispatch!(client, payout)
        response = client.create_send_money_request(account_id: payout.source_account_id, amount_minor: payout.amount_minor, body: ach_body(payout))
        request = Contract.send_money_request(response)

        record_dispatch_result!(payout, request)
        payout
      rescue PayrollProviders::MercuryClient::WritesDisabled
        payout.with_lock do
          payout.update!(submitted_by: nil, submitted_at: nil) if payout.submission_unconfirmed?
        end
        blocked!("mercury_writes_disabled")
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
        payout.released_at.nil? && payout.submission_unconfirmed? && payout.submitted_at.present? && payout.idempotency_key.match?(RECOVERY_MARKER)
      end

      def discover_request_id!(client, payout)
        matches = []
        cursors = []
        MAX_RECOVERY_REQUEST_PAGES.times do
          requests, cursor = Contract.send_money_requests(
            client.send_money_requests(account_id: payout.source_account_id, start_after: cursors.last))
          matches.concat(requests.select { |request| recovery_matches?(request, payout) })
          unless cursor
            blocked!("mercury_recovery_no_unique_match") unless matches.one?
            return matches.first.request_id
          end
          blocked!("mercury_recovery_incomplete") if cursors.include?(cursor)
          cursors << cursor
        end
        blocked!("mercury_recovery_incomplete")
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
        payout.update!(provider_request_id: request.request_id, request_status: request.status,
          payout_status: status_for(request.status), failure_reason: nil)
      end

      def apply_request!(payout, request)
        status = request.status
        payout.with_lock do
          blocked!("submission_uncertain") if payout.request_conflicted?
          blocked!("request_mismatch") unless payout.released_at.nil? && request.request_id == payout.provider_request_id && request_matches?(request, payout)
          next if payout.request_status.in?(%w[rejected cancelled])
          next if payout.request_status == "approved" && status == "pendingApproval"

          if payout.transaction_status.present? || payout.payout_status == "approved"
            payout.update!(request_status: status)
          else
            payout.update!(request_status: status, payout_status: status_for(status),
              failure_reason: status.in?(%w[rejected cancelled]) ? status : payout.failure_reason)
          end
        end
      end

      def apply_transaction!(payout, client)
        observed = payout.attributes
        entries, total = Contract.transactions(client.request_transactions(account_id: payout.source_account_id,
          request_id: payout.provider_request_id, start: payout.created_at - 1.day))
        return unless total == entries.size
        matches = entries.select do |entry|
          entry.request_id == payout.provider_request_id && entry.account_id == payout.source_account_id &&
            entry.kind == Contract::OUTGOING_KIND && entry.amount_minor == -payout.amount_minor
        end
        return unless matches.one?

        apply_matching_transaction!(payout, matches.first, observed)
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
        payout.idempotency_key.match?(RECOVERY_MARKER) &&
          payout.payout_status == "unsent" && payout.released_at.nil? && !payout.pto_reconciliation_required? &&
          payout.submitted_at.nil? && payout.submitted_by_id.nil? &&
          payout.provider_request_id.nil? && payout.provider_transaction_id.nil? &&
          payout.request_status.nil? && payout.transaction_status.nil? && payout.settled_at.nil? && payout.failure_reason.nil?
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
