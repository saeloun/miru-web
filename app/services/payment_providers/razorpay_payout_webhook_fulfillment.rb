# frozen_string_literal: true

module PaymentProviders
  class RazorpayPayoutWebhookFulfillment
    STATUS_BY_EVENT = {
      "payout.pending" => :pending,
      "payout.queued" => :queued,
      "payout.initiated" => :processing,
      "payout.processed" => :processed,
      "payout.updated" => nil,
      "payout.failed" => :failed,
      "payout.rejected" => :failed,
      "payout.reversed" => :reversed,
      "payout.cancelled" => :cancelled
    }.freeze
    STATUS_RANK = {
      "queued" => 0,
      "pending" => 1,
      "processing" => 2,
      "processed" => 3
    }.freeze

    attr_reader :payload, :signature, :error, :error_code

    def initialize(payload:, signature:)
      @payload = payload.to_s
      @signature = signature.to_s
    end

    def process
      return unsupported_event_success unless STATUS_BY_EVENT.key?(event)
      return process_salary if salary_payout
      return fail_with("Razorpay payout not found") if payout.blank?
      return fail_with("Razorpay webhook secret is not configured") if provider&.webhook_secret.blank?
      return fail_with("Invalid Razorpay webhook signature", :invalid_signature) unless valid_signature?

      payout.with_lock do
        if transition_allowed?
          payout.update!(
            status: next_status,
            failure_reason: failure_reason,
            raw_response: payout.raw_response.merge("webhook" => parsed_payload),
            processed_at: processed_at
          )
        end
      end
      true
    rescue JSON::ParserError
      fail_with("Invalid Razorpay webhook payload")
    rescue ActiveRecord::RecordInvalid => exception
      fail_with(exception.record.errors.full_messages.to_sentence)
    end

    private

      def parsed_payload
        @_parsed_payload ||= JSON.parse(payload)
      end

      def event
        parsed_payload["event"].to_s
      end

      def unsupported_event_success
        true
      end

      def payout
        @_payout ||= RazorpayPayout.find_by(external_id: payout_entity["id"].to_s)
      end

      def salary_payout
        id = payout_entity["id"]
        return unless id.is_a?(String) && id.match?(/\Apout_[A-Za-z0-9]+\z/)

        @_salary_payout ||= PayrollRazorpayPayout.find_by(razorpay_payout_id: id) || unresolved_salary_payout
      end

      def unresolved_salary_payout
        reference = payout_entity["reference_id"]
        return unless reference.is_a?(String) && reference.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/)

        PayrollRazorpayPayout.open.where(payout_status: "unsent", razorpay_payout_id: nil)
          .where.not(submitted_at: nil).find_by(idempotency_key: reference)
      end

      def process_salary
        return fail_with("Razorpay webhook secret is not configured") if salary_provider&.webhook_secret.blank?
        return fail_with("Invalid Razorpay webhook signature", :invalid_signature) unless salary_signature_valid?

        salary_payout.payroll_run.with_lock do
          salary_payout.lock!
          status = salary_status
          unless salary_identity_matches?(status)
            return fail_with("Razorpay salary payout does not match the approved payment")
          end
          salary_payout.observe_provider_status!(external_id: payout_entity["id"], status:,
            failure_code: status == "failed" ? failure_reason.to_s.first(200).presence : nil)
        end
        true
      end

      def salary_identity_matches?(status)
        salary_source_matches?(status) &&
          salary_payout.provider_reference == payout_entity["reference_id"] &&
          salary_payout.validated_fund_account_id.present? &&
          salary_payout.validated_fund_account_id == payout_entity["fund_account_id"] &&
          salary_payout.amount_minor == payout_entity["amount"] && payout_entity["currency"] == "INR" &&
          payout_entity["mode"] == "NEFT" && payout_entity["purpose"] == "salary" &&
          (salary_payout.razorpay_payout_id == payout_entity["id"] ||
            (salary_payout.razorpay_payout_id.nil? && salary_payout.submission_unknown?))
      end

      def salary_source_matches?(status)
        salary_payout.source_matches?(salary_provider) ||
          (status == "reversed" && salary_payout.razorpay_payout_id.present? &&
            salary_payout.razorpay_payout_id == payout_entity["id"])
      end

      def salary_provider
        @salary_provider ||= salary_payout.company.payments_providers.find_by(name: PaymentsProvider::RAZORPAY_PROVIDER)
      end

      def salary_signature_valid?
        return false if signature.blank?

        PaymentProviders::RazorpayClient.new(provider: salary_provider).verify_webhook_signature(
          payload:, signature:, webhook_secret: salary_provider.webhook_secret
        )
      end

      def salary_status
        entity_status = payout_entity["status"]
        value = event == "payout.rejected" ? "rejected" : (STATUS_BY_EVENT.fetch(event) || entity_status).to_s
        value = "processing" if value == "initiated"
        return if PayrollRazorpayPayout::NO_TRANSFER_STATUSES.include?(value) && entity_status != value

        value if PayrollRazorpayPayout::PAYOUT_STATUSES.include?(value)
      end

      def payout_entity
        @_payout_entity ||= parsed_payload.dig("payload", "payout", "entity") || {}
      end

      def provider
        @_provider ||= payout&.payment&.company&.payments_providers&.find_by(
          name: PaymentsProvider::RAZORPAY_PROVIDER,
          enabled: true
        )
      end

      def valid_signature?
        return false if signature.blank?

        PaymentProviders::RazorpayClient.new(provider:).verify_webhook_signature(
          payload:,
          signature:,
          webhook_secret: provider.webhook_secret
        )
      end

      def failure_reason
        payout_entity["failure_reason"].presence ||
          payout_entity.dig("status_details", "description").presence ||
          payout_entity.dig("error", "description").presence
      end

      def next_status
        STATUS_BY_EVENT.fetch(event) || status_from_payload || :processing
      end

      def status_from_payload
        status = payout_entity["status"].to_s
        return :processing if status == "initiated"
        return :failed if status == "rejected"

        status.to_sym if RazorpayPayout.statuses.key?(status)
      end

      def processed_at
        timestamp = payout_entity["processed_at"].presence
        return if timestamp.blank?

        Time.zone.at(timestamp.to_i)
      end

      def transition_allowed?
        current_status = payout.status
        target_status = next_status.to_s

        return target_status == "reversed" if current_status == "processed"
        return false if payout.terminal?
        return true unless STATUS_RANK.key?(current_status) && STATUS_RANK.key?(target_status)

        STATUS_RANK.fetch(target_status) > STATUS_RANK.fetch(current_status)
      end

      def fail_with(message, code = nil)
        @error = message
        @error_code = code
        false
      end
  end
end
