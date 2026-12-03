# frozen_string_literal: true

module Payroll
  # Sends an approved USD consultant line through Mercury ACH.
  #
  # The request uses +request-send-money+ so dashboard approval stays in front of
  # the money movement. The payload is +paymentMethod: ach+ and does not include
  # an international-wire purpose or fee. INR wires stay on {MercuryPayment}.
  class MercuryUsdPayment
    Contract = PayrollProviders::MercuryContract

    def initialize(run)
      @run = run
      @company_id = run.company_id
    end

    # Returns the USD lines on this run and any open ACH payout for each consultant.
    def review
      Entitlement.require!(@company_id)
      { currency: @run.currency, writes_enabled: writes_enabled?, lines: lines.filter_map { |line| line_review(line) } }
    end

    # Matches a Mercury recipient to the consultant's US bank profile and stores an unsent payout.
    #
    # A previous rejected, cancelled, failed, or reversed payout is released first so one
    # open row remains. The Mercury call happens before the run lock.
    def link!(actor:, employment_id:, recipient_id:)
      authorize_owner!(actor)
      employment = find_employment(employment_id)
      prepared = prepared_line!(employment)
      recipient = read_recipient!(recipient_id)
      blocked!("recipient_mismatch") unless recipient_matches?(recipient, prepared.fetch(:details))
      @run.with_lock do
        authorize_owner!(actor)
        prepared = prepared_line!(employment)
        release_retryable!(employment.id)
        blocked!("payout_in_progress") if open_payout(employment.id)
        create_payout!(actor, employment, prepared, recipient)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Workflow::Conflict, "An ACH payout is already open for this consultant"
    end

    # Queues the ACH approval request. A repeated call keeps the original idempotency key.
    def submit!(actor:, payout_id:)
      authorize_owner!(actor)
      payout = find_payout(payout_id)
      blocked!("mercury_writes_disabled") unless writes_enabled?
      @run.with_lock do
        payout.lock!
        authorize_owner!(actor)
        ensure_submittable!(payout)
      end
      dispatch!(actor, payout)
    end

    # Reads the approval request and, once approved, the transaction Mercury created for it.
    def refresh!(actor:, payout_id:)
      authorize_show!(actor)
      payout = find_payout(payout_id)
      blocked!("request_missing") if payout.provider_request_id.blank?
      request = Contract.send_money_request(connection.client.send_money_request(payout.provider_request_id))
      blocked!("request_mismatch") unless request_matches?(request, payout)
      apply_request!(payout, request)
      apply_transaction!(payout) if payout.request_status == "approved"
      payout.reload
    rescue PayrollProviders::MercuryClient::Rejected
      blocked!("mercury_rejected")
    rescue PayrollProviders::MercuryClient::Ambiguous, PayrollProviders::Error
      raise Workflow::Conflict, "Mercury's response was unclear. Refresh again before treating this payout as settled."
    end

    private

      def lines
        @run.current_revision&.payroll_payload&.fetch("lines", []) || []
      end

      def line_review(line)
        return unless line["pay_type"] == "consultant" && line["currency"] == "USD"

        employment = Employment.find_by(id: line["employment_id"], company_id: @company_id)
        return unless employment

        details = us_details(employment)
        payout = open_payout(employment.id)
        blockers = line_blockers(employment, line, details)
        {
          "employment_id" => employment.id, "name" => employment.user.full_name,
          "amount_minor" => line.dig("amounts", "net_minor"), "account_mask" => details["bank_account_number"].to_s.last(4),
          "blockers" => blockers, "payout" => payout && payout_json(payout)
        }
      end

      def payout_json(payout)
        payout.slice("id", "payout_status", "request_status", "transaction_status", "amount_minor", "account_mask",
          "provider_request_id", "failure_reason").merge("settled" => payout.settled?)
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
        blocked!("split_not_supported") if PayrollSplitArrangement.current_for(employment)&.active?
        blocked!("india_handoff_open") if PayrollIndiaHandoff.active.exists?(company_id: @company_id, payroll_run_id: @run.id, employment_id: employment.id)
        blocked!("mercury_wire_open") if PayrollPaymentGroup.where(company_id: @company_id, payroll_run_id: @run.id, employment_id: employment.id).any? { |group| group.in_flight_legs.exists? }
        { line:, details:, terms:, net: }
      end

      def ensure_submittable!(payout)
        prepared_line!(payout.employment)
        blocked!("payout_not_unsent") unless payout.payout_status == "unsent" && payout.provider_request_id.blank? && payout.released_at.nil?
        blocked!("bank_details_changed") unless payout.bank_details_digest == MercuryUsd.bank_digest(us_details(payout.employment))
        blocked!("amount_changed") unless payout.amount_minor == prepared_line!(payout.employment).fetch(:net)
      end

      def create_payout!(actor, employment, prepared, recipient)
        PayrollMercuryUsdPayout.create!(
          company_id: @company_id, payroll_run: @run, payroll_revision: @run.current_revision, employment:,
          consultant_compensation: prepared.fetch(:terms), prepared_by: actor, amount_minor: prepared.fetch(:net),
          environment: connection.environment, source_account_id: connection.source_account_id,
          mercury_recipient_id: recipient.id, idempotency_key: SecureRandom.uuid,
          account_mask: prepared.dig(:details, "bank_account_number").last(4),
          bank_details_digest: MercuryUsd.bank_digest(prepared.fetch(:details)),
          recipient_digest: MercurySetup.digest(recipient.to_h.transform_keys(&:to_s).sort.to_h),
          line_digest: IndiaHandoff.line_digest(prepared.fetch(:line))
        )
      end

      def dispatch!(actor, payout)
        response = connection.client.create_send_money_request(account_id: payout.source_account_id, amount_minor: payout.amount_minor, body: ach_body(payout))
        request = Contract.send_money_request(response)
        unless request_matches?(request, payout)
          raise Workflow::Conflict, "Mercury accepted a request that does not match this payout"
        end

        payout.update!(submitted_by: actor, submitted_at: Time.current, provider_request_id: request.request_id, request_status: request.status,
          payout_status: status_for(request.status), failure_reason: nil)
        payout
      rescue PayrollProviders::MercuryClient::WritesDisabled
        blocked!("mercury_writes_disabled")
      rescue PayrollProviders::MercuryClient::Rejected
        blocked!("mercury_rejected")
      rescue PayrollProviders::MercuryClient::Ambiguous, PayrollProviders::Error
        raise Workflow::Conflict, "Mercury's response was unclear. Submit again with the same payout before starting another."
      end

      def ach_body(payout)
        { "recipientId" => payout.mercury_recipient_id, "paymentMethod" => "ach", "idempotencyKey" => payout.idempotency_key,
          "note" => "Consultant payroll #{@run.period.strftime('%Y-%m')}" }
      end

      def apply_request!(payout, request)
        payout.update!(request_status: request.status, payout_status: status_for(request.status),
          failure_reason: request.status.in?(%w[rejected cancelled]) ? request.status : payout.failure_reason)
      end

      def apply_transaction!(payout)
        entries, = Contract.transactions(connection.client.request_transactions(account_id: payout.source_account_id,
          request_id: payout.provider_request_id, start: payout.created_at - 1.day))
        sent = entries.find do |entry|
          entry.request_id == payout.provider_request_id && entry.kind != Contract::FEE_KIND && entry.amount_minor.abs == payout.amount_minor
        end
        return unless sent

        settled_at = sent.status == "sent" ? (payout.settled_at || Time.current) : nil
        payout.update!(transaction_status: sent.status, provider_transaction_id: sent.id, failure_reason: sent.failure_reason,
          payout_status: sent.status.in?(PayrollMercuryUsdPayout::STATUSES) ? sent.status : payout.payout_status, settled_at:)
      end

      def request_matches?(request, payout)
        request.account_id == payout.source_account_id && request.recipient_id == payout.mercury_recipient_id &&
          request.payment_method == "ach" && request.amount_minor == payout.amount_minor
      end

      def status_for(request_status)
        { "pendingApproval" => "pending_approval", "approved" => "approved", "rejected" => "rejected", "cancelled" => "cancelled" }.fetch(request_status)
      end

      def read_recipient!(recipient_id)
        blocked!("recipient_id_invalid") unless recipient_id.is_a?(String) && recipient_id.match?(PayrollMercuryConnection::UUID)

        Contract.ach_recipient(connection.client.recipient(recipient_id))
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

      def release_retryable!(employment_id)
        payout = open_payout(employment_id)
        payout.update!(released_at: Time.current) if payout&.retryable?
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

      def writes_enabled?
        connection.present? && MercuryWrites.enabled?(@company_id, connection.environment)
      end

      def authorize_owner!(actor)
        unless @run.eligible_actor?(actor, "final") && User.kept.exists?(id: actor.id, current_workspace_id: @company_id)
          raise Workflow::NotAuthorized, "An active owner in this workspace is required"
        end
      end

      def authorize_show!(actor)
        raise Workflow::NotAuthorized, "An owner or the assigned accounts reviewer is required" unless PayrollRunPolicy.new(actor, @run).show?
      end

      def blocked!(code)
        raise MercuryPayment::Blocked, code
      end
  end
end
