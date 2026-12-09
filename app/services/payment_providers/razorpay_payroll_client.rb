# frozen_string_literal: true

require "json"
require "net/http"

module PaymentProviders
  # Calls the RazorpayX Payroll contractor-payment API.
  #
  # Every request is a JSON POST to +https://payroll.razorpay.com/api/contractorPayment+.
  # Authentication is the Payroll Settings API id and key, sent in the body. Those
  # credentials are not the RazorpayX payout key id and secret.
  class RazorpayPayrollClient
    class Error < StandardError; end
    class NotSent < Error; end
    class CredentialsMissing < NotSent; end
    class Rejected < Error; end

    ENDPOINT = URI("https://payroll.razorpay.com/api/contractorPayment")

    def initialize(provider:)
      @provider = provider
    end

    # Creates a contractor payment and returns the parsed provider body.
    #
    # +data+ must already use the provider's field names, including +executeOn+,
    # +amount+, and +tax+ in rupees.
    def create_payment(data)
      post("create", data)
    end

    # Deletes a contractor payment that has not been executed.
    #
    # +payment_id+ is the integer +payment-id+ returned when the payment was created.
    def delete_payment(payment_id)
      post("delete", { id: payment_id })
    end

    # Returns contractor payments that have been created and not yet executed.
    def pending_payments
      post("list-pending")
    end

    # Returns the amount, tax, purpose, and paid flag for one contractor payment.
    #
    # +payment_id+ is the integer +payment-id+ returned when the payment was created.
    def payment_status(payment_id)
      post("get-status", { id: payment_id })
    end

    private

      def post(subtype, data = nil)
        raise CredentialsMissing, "RazorpayX Payroll API id and key are required" unless provider.payroll_api_configured?

        request = Net::HTTP::Post.new(ENDPOINT)
        request["Accept"] = "application/json"
        request["Content-Type"] = "application/json"
        request["User-Agent"] = "Miru"
        request.body = JSON.generate(payload(subtype, data))
        response = perform(request)
        interpret(subtype, response)
      rescue JSON::GeneratorError
        raise NotSent, "RazorpayX Payroll request could not be prepared"
      rescue Timeout::Error, IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError,
        Net::HTTPBadResponse, Net::ProtocolError
        raise Error, "RazorpayX Payroll request could not be confirmed"
      end

      def perform(request)
        connection = http
        begin
          connection.start
        rescue Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH,
          Errno::ENETUNREACH, OpenSSL::SSL::SSLError
          raise NotSent, "Could not connect to RazorpayX Payroll before sending the request"
        end
        begin
          connection.request(request)
        ensure
          connection.finish if connection.started?
        end
      end

      def payload(subtype, data)
        body = {
          auth: { id: Integer(provider.payroll_api_id), key: provider.payroll_api_key },
          request: { type: "contractor-payment", "sub-type": subtype }
        }
        body[:data] = data if data
        body
      rescue ArgumentError
        raise CredentialsMissing, "RazorpayX Payroll API id and key are required"
      end

      def http
        Net::HTTP.new(ENDPOINT.host, ENDPOINT.port).tap do |connection|
          connection.use_ssl = true
          connection.open_timeout = 10
          connection.read_timeout = 30
          connection.max_retries = 0
        end
      end

      def interpret(subtype, response)
        raise Error, "RazorpayX Payroll request could not be confirmed" if response.is_a?(Net::HTTPRedirection)

        body = JSON.parse(response.body.to_s)
        return body if accepted?(subtype, response.code.to_i, body)

        message = rejection_message(body)
        raise Rejected, message if (400..499).cover?(response.code.to_i) && ![408, 429].include?(response.code.to_i) && message

        raise Error, "RazorpayX Payroll request could not be confirmed"
      rescue JSON::ParserError
        raise Error, "RazorpayX Payroll request could not be confirmed"
      end

      def accepted?(subtype, status, body)
        return false unless (200..299).cover?(status) && body.is_a?(Hash)

        case subtype
        when "create", "delete" then body["status"] == "ok"
        when "list-pending" then body["payments"].is_a?(Array)
        when "get-status" then body["paid"].is_a?(TrueClass) || body["paid"].is_a?(FalseClass)
        else false
        end
      end

      def rejection_message(body)
        return "RazorpayX Payroll rejected the contractor payment" unless body.is_a?(Hash)

        text = body["message"].presence || body["error"].presence
        text = text["description"] if text.is_a?(Hash)
        return "RazorpayX Payroll rejected the contractor payment" unless text.is_a?(String)

        cleaned = text.strip
        return "RazorpayX Payroll rejected the contractor payment" if cleaned.blank? || cleaned.length > 300
        return "RazorpayX Payroll rejected the contractor payment" if cleaned.include?(provider.payroll_api_key.to_s)

        cleaned
      end

      attr_reader :provider
  end
end
