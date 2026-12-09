# frozen_string_literal: true

module Payroll
  # Creates, deletes, and refreshes RazorpayX Payroll contractor payments.
  #
  # The contractor must already exist in RazorpayX Payroll. This service does not
  # create or dismiss people, and it does not submit a payroll run.
  class ContractorPayments
    class Blocked < StandardError
      attr_reader :codes

      def initialize(codes)
        @codes = Array(codes).map(&:to_s)
        super(@codes.join(", "))
      end
    end

    class OutcomeUnknown < StandardError; end

    def initialize(company)
      @company = company
    end

    # Returns credential state, payable consultants, and the latest local payments.
    #
    # This read does not call RazorpayX Payroll.
    def review
      Entitlement.require!(company.id)
      {
        writes_enabled: writes_enabled?,
        credentials_configured: provider&.payroll_api_configured? || false,
        consultants: consultants,
        payments: payments.map { |payment| payment_json(payment) }
      }
    end

    # Creates one contractor payment and stores the returned payment id.
    #
    # Amount and tax are rupee strings with at most two decimal places. The payment
    # is stored before the request. A timeout stays +unknown+ and blocks another
    # payment for that consultant until refresh can match it.
    def create!(actor:, employment_id:, amount:, tax:, purpose:, execute_on:, remarks:)
      Entitlement.require!(company.id)
      employment = consultant!(employment_id)
      amount_minor = minor!(amount, "invalid_amount", allow_zero: false)
      tax_minor = minor!(tax, "invalid_tax", allow_zero: true)
      blocked!("invalid_purpose") unless PayrollContractorPayment::PURPOSES.include?(purpose.to_s)
      date = execute_on!(execute_on)
      note = remarks.to_s.strip
      blocked!("remarks_too_long") if note.length > 500
      blocked!("contractor_email_missing") if employment.user.email.blank? || actor.email.blank?
      ensure_ready!

      payment = reserve!(actor, employment, amount_minor, tax_minor, purpose.to_s, date, note.presence)
      dispatch_create!(payment, actor, employment)
      payment
    end

    # Deletes a pending contractor payment by the id RazorpayX Payroll returned.
    #
    # A payment already marked paid is left unchanged.
    def delete!(actor:, id:)
      Entitlement.require!(company.id)
      blocked!("actor_required") if actor&.email.blank?
      ensure_ready!
      payment = open_payment!(id)
      apply_status!(payment, client.payment_status(payment.provider_payment_id))
      blocked!("already_paid") if payment.status == "paid"

      client.delete_payment(payment.provider_payment_id)
      payment.update!(status: "deleted", deleted_at: Time.current, failure_message: nil)
      payment
    rescue PaymentProviders::RazorpayPayrollClient::Rejected => error
      blocked!(error.message)
    rescue PaymentProviders::RazorpayPayrollClient::Error
      raise OutcomeUnknown
    end

    # Refreshes unknown payments from the pending list and pending payments from status.
    def sync!(actor:)
      Entitlement.require!(company.id)
      blocked!("actor_required") if actor&.email.blank?
      ensure_ready!
      pending = client.pending_payments
      blocked!("payroll_response_invalid") unless pending_collection?(pending)

      unknowns.each { |payment| adopt!(payment, pending.fetch("payments")) }
      pending_payments.each do |payment|
        refresh_pending_payment!(payment)
      end
      review
    rescue PaymentProviders::RazorpayPayrollClient::Rejected => error
      blocked!(error.message)
    rescue PaymentProviders::RazorpayPayrollClient::Error
      raise OutcomeUnknown
    end

    private

      attr_reader :company

      def refresh_pending_payment!(payment)
        apply_status!(payment, client.payment_status(payment.provider_payment_id))
      rescue Blocked => error
        payment.update!(failure_message: safe_failure(error.codes.join(", ")))
      rescue PaymentProviders::RazorpayPayrollClient::Rejected => error
        payment.update!(failure_message: safe_failure(error.message))
      rescue PaymentProviders::RazorpayPayrollClient::Error
        payment.update!(failure_message: "RazorpayX Payroll status could not be confirmed")
      end

      def dispatch_create!(payment, actor, employment)
        body = client.create_payment(create_data(payment, actor, employment))
        provider_id = provider_payment_id(body["payment-id"])
        raise PaymentProviders::RazorpayPayrollClient::Error unless body.is_a?(Hash) && body["status"] == "ok" && provider_id

        mark_pending_if_unknown!(payment, provider_id)
      rescue PaymentProviders::RazorpayPayrollClient::Rejected => error
        reject_if_unknown!(payment, safe_failure(error.message), error.message)
      rescue PaymentProviders::RazorpayPayrollClient::CredentialsMissing
        reject_if_unknown!(payment, "RazorpayX Payroll API credentials were missing", "razorpay_payroll_not_configured")
      rescue PaymentProviders::RazorpayPayrollClient::NotSent => error
        reject_if_unknown!(payment, safe_failure(error.message), "razorpay_payroll_not_sent")
      rescue PaymentProviders::RazorpayPayrollClient::Error
        adopt_after_unknown!(payment)
        raise OutcomeUnknown unless payment.reload.status == "pending"

        payment
      end

      def mark_pending_if_unknown!(payment, provider_id)
        payment.with_lock do
          payment.update!(status: "pending", provider_payment_id: provider_id, failure_message: nil) if payment.status == "unknown"
        end
        payment
      end

      def reject_if_unknown!(payment, message, code)
        payment.with_lock do
          payment.update!(status: "rejected", failure_message: message) if payment.status == "unknown"
        end
        blocked!(code)
      end

      def adopt_after_unknown!(payment)
        pending = client.pending_payments
        return unless pending_collection?(pending)

        adopt!(payment, pending.fetch("payments"))
      rescue PaymentProviders::RazorpayPayrollClient::Error, PaymentProviders::RazorpayPayrollClient::Rejected
        nil
      end

      def adopt!(payment, items)
        matches = items.select { |item| matches_payment?(payment, item) }
        return unless matches.one?

        provider_id = provider_payment_id(matches.first["id"])
        return unless provider_id

        mark_pending_if_unknown!(payment, provider_id)
      end

      def matches_payment?(payment, item)
        return false unless item.is_a?(Hash)

        item["remarks"].to_s.include?(payment.reference_token) &&
          item["to"].to_s.casecmp?(payment.employment.user.email) &&
          same_money?(item["amount"], payment.amount_minor) &&
          same_money?(item["tax"], payment.tax_minor) &&
          item["purpose"] == payment.purpose
      end

      def apply_status!(payment, body)
        paid = body["paid"] if body.is_a?(Hash)
        blocked!("payroll_response_invalid") unless paid == true || paid == false
        blocked!("payroll_amount_changed") unless same_money?(body["amount"], payment.amount_minor) && same_money?(body["tax"], payment.tax_minor)
        unless body["paid"] == true
          payment.update!(failure_message: nil) if payment.failure_message.present?
          return payment
        end

        payment.update!(status: "paid", paid_at: payment.paid_at || Time.current, failure_message: nil)
        payment
      end

      def create_data(payment, actor, employment)
        {
          from: actor.email, to: employment.user.email, executeOn: payment.execute_on.iso8601,
          remarks: [payment.remarks, payment.reference_token].compact.join("\n"),
          purpose: payment.purpose, amount: rupees(payment.amount_minor), tax: rupees(payment.tax_minor)
        }
      end

      def reserve!(actor, employment, amount_minor, tax_minor, purpose, date, note)
        company.with_lock do
          blocked!("submission_outcome_unknown") if PayrollContractorPayment.exists?(company:, employment:, status: "unknown")
          PayrollContractorPayment.create!(
            company:, employment:, created_by: actor, amount_minor:, tax_minor:, purpose:, execute_on: date,
            remarks: note, reference_token: "miru-#{SecureRandom.uuid}", status: "unknown"
          )
        end
      rescue ActiveRecord::RecordNotUnique
        blocked!("submission_outcome_unknown")
      end

      def consultant!(employment_id)
        employment = Employment.kept.includes(:user).find_by(id: employment_id, company_id: company.id)
        blocked!("consultant_required") unless employment&.consultant_compensations&.exists?

        employment
      end

      def open_payment!(id)
        payment = PayrollContractorPayment.find_by(id:, company_id: company.id)
        blocked!("payment_not_found") unless payment&.status == "pending" && payment.provider_payment_id.present?

        payment
      end

      def ensure_ready!
        blocked!("razorpay_payroll_writes_disabled") unless writes_enabled?
        blocked!("razorpay_payroll_not_configured") unless provider&.payroll_api_configured?
      end

      def writes_enabled?
        Entitlement.enabled?(company.id) && ENV["MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT"] == "live"
      end

      def consultants
        Employment.kept.where(company_id: company.id).joins(:consultant_compensations, :user).includes(:user)
          .distinct.order(:id).filter_map do |employment|
            email = employment.user.email
            next if email.blank?

            { "id" => employment.id, "name" => employment.user.full_name, "email" => email }
          end
      end

      def payments
        PayrollContractorPayment.where(company_id: company.id).includes(employment: :user).order(id: :desc).limit(50)
      end

      def unknowns
        PayrollContractorPayment.where(company_id: company.id, status: "unknown").includes(employment: :user)
      end

      def pending_payments
        PayrollContractorPayment.where(company_id: company.id, status: "pending").where.not(provider_payment_id: nil)
      end

      def payment_json(payment)
        {
          "id" => payment.id, "employment_id" => payment.employment_id,
          "name" => payment.employment.user.full_name, "email" => payment.employment.user.email,
          "amount_minor" => payment.amount_minor, "tax_minor" => payment.tax_minor,
          "purpose" => payment.purpose, "execute_on" => payment.execute_on.iso8601,
          "remarks" => payment.remarks, "status" => payment.status,
          "provider_payment_id" => payment.provider_payment_id&.to_s, "failure_message" => payment.failure_message
        }
      end

      def minor!(value, code, allow_zero:)
        text = value.to_s.strip
        blocked!(code) unless text.match?(/\A\d{1,10}(\.\d{1,2})?\z/)

        minor = (BigDecimal(text) * 100).to_i
        blocked!(code) if minor > 10_000_000_000 || (minor.zero? && !allow_zero)
        minor
      end

      def execute_on!(value)
        text = value.to_s
        blocked!("invalid_execute_on") unless text.match?(/\A\d{4}-\d{2}-\d{2}\z/)

        date = Date.iso8601(text)
        blocked!("invalid_execute_on") unless (2000..2099).cover?(date.year)
        date
      rescue Date::Error
        blocked!("invalid_execute_on")
      end

      def rupees(minor)
        whole, fraction = minor.divmod(100)
        fraction.zero? ? whole : format("%.2f", minor / 100.0).to_f
      end

      def same_money?(remote, minor)
        decimal = BigDecimal(remote.to_s)
        decimal.scale <= 2 && (decimal * 100).to_i == minor
      rescue ArgumentError
        false
      end

      def provider_payment_id(value)
        text = value.is_a?(Integer) ? value.to_s : value
        return unless text.is_a?(String) && text.match?(/\A[1-9]\d{0,17}\z/)

        text.to_i
      end

      def pending_collection?(body)
        body.is_a?(Hash) && body["payments"].is_a?(Array) && body["count"].is_a?(Integer)
      end

      def safe_failure(message)
        message.to_s.truncate(300)
      end

      def provider
        PaymentsProvider.find_by(company_id: company.id, name: PaymentsProvider::RAZORPAY_PROVIDER)
      end

      def client
        PaymentProviders::RazorpayPayrollClient.new(provider:)
      end

      def blocked!(code)
        raise Blocked, code
      end
  end
end
