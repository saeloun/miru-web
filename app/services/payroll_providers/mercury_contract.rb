# frozen_string_literal: true

module PayrollProviders
  module MercuryContract
    Request = Data.define(:request_id, :account_id, :recipient_id, :payment_method, :amount_minor, :status, :memo,
      :created_at, :scheduled_send_on, :approvers_required, :requester_may_approve, :approval_observed)
    Transaction = Data.define(:id, :account_id, :request_id, :amount_minor, :status, :kind, :failure_reason)
    Recipient = Data.define(:id, :status, :name, :swift_code, :account_number, :ifsc_code)
    AchRecipient = Data.define(:id, :status, :name, :account_number, :routing_number, :account_type)
    Account = Data.define(:id, :name, :account_mask, :legal_business_name, :status, :type)

    UUID = PayrollMercuryConnection::UUID
    REQUEST_STATUSES = PayrollPaymentInstruction::REQUEST_STATUSES
    TRANSACTION_STATUSES = PayrollPaymentInstruction::TRANSACTION_STATUSES
    PAYMENT_METHODS = %w[ach check domesticWire internationalWire realTimePayment].freeze
    FEE_KIND = "wireFee"
    OUTGOING_KIND = "outgoingPayment"

    module_function

    def send_money_request(value, observe_reviews: false)
      hash = object(value)
      created_at = time(hash["createdAt"])
      Request.new(
        request_id: uuid(hash["requestId"]), account_id: uuid(hash["accountId"]), recipient_id: uuid(hash["recipientId"]),
        payment_method: member(hash["paymentMethod"], PAYMENT_METHODS), amount_minor: minor_units(hash["amount"]),
        status: member(hash["status"], REQUEST_STATUSES), memo: optional_string(hash["memo"]), created_at:,
        scheduled_send_on: optional_date(hash["scheduledSendDate"]),
        approvers_required: optional_integer(hash["numberOfApproversRequired"]),
        requester_may_approve: optional_boolean(hash["requesterMayApprove"]),
        approval_observed: observe_reviews && recorded_approval?(hash["reviews"])
      )
    end

    def send_money_requests(value, observe_reviews: false)
      hash = object(value)
      requests = hash["requests"]
      malformed! unless requests.is_a?(Array)
      page = object(hash["page"])
      next_page = page.fetch("nextPage") { malformed! }
      [requests.map { |entry| send_money_request(entry, observe_reviews:) }, next_page.nil? ? nil : uuid(next_page)]
    end

    def approval_review_statuses(value, created_at:)
      reviews = object(value)["reviews"]
      malformed! unless reviews.is_a?(Array)

      previous = created_at
      reviews.map do |review|
        review = object(review)
        reviewed_at = approval_review_time(review)
        malformed! unless reviewed_at >= previous

        previous = reviewed_at
        member(review["status"], %w[approved rejected])
      end
    end

    def recorded_approval?(reviews)
      return false unless reviews.is_a?(Array)

      reviews.any? { |review| review.is_a?(Hash) && review["status"] == "approved" }
    end

    def request_id(value)
      candidate = value["requestId"] if value.is_a?(Hash)
      candidate if candidate.is_a?(String) && candidate.match?(UUID)
    end

    def transaction(value)
      hash = object(value)
      Transaction.new(
        id: string(hash["id"]), account_id: string(hash["accountId"]), request_id: optional_string(hash["requestId"]),
        amount_minor: minor_units(hash["amount"]), status: member(hash["status"], TRANSACTION_STATUSES),
        kind: string(hash["kind"]), failure_reason: optional_string(hash["reasonForFailure"])&.slice(0, 200)
      )
    end

    def transactions(value)
      hash = object(value)
      entries = hash["transactions"]
      total = hash["total"]
      malformed! unless entries.is_a?(Array) && total.is_a?(Integer)
      [entries.map { |entry| transaction(entry) }, total]
    end

    def request_transaction_present?(value, request_id:, account_id:)
      entries = object(value)["transactions"]
      return false unless entries.is_a?(Array)

      entries.any? do |entry|
        entry.is_a?(Hash) && entry["requestId"] == request_id && entry["accountId"] == account_id
      end
    end

    def recipient(value)
      hash = object(value)
      routing = hash["internationalWireRoutingInfo"]
      routing = {} unless routing.is_a?(Hash)
      india = routing.dig("countrySpecific", "india")
      Recipient.new(
        id: uuid(hash["id"]), status: member(hash["status"], %w[active deleted]), name: string(hash["name"]),
        swift_code: optional_string(routing["swiftCode"]), account_number: optional_string(routing["iban"]),
        ifsc_code: india.is_a?(Hash) ? optional_string(india["ifscCode"]) : nil
      )
    end

    # Reads the domestic ACH routing block. International-wire parsing stays on {#recipient}.
    def ach_recipient(value)
      hash = object(value)
      routing = hash["electronicRoutingInfo"]
      routing = {} unless routing.is_a?(Hash)
      AchRecipient.new(
        id: uuid(hash["id"]), status: member(hash["status"], %w[active deleted]), name: string(hash["name"]),
        account_number: optional_string(routing["accountNumber"]), routing_number: optional_string(routing["routingNumber"]),
        account_type: optional_string(routing["electronicAccountType"])
      )
    end

    def account(value)
      hash = object(value)
      Account.new(
        id: uuid(hash["id"]), name: string(hash["name"]), account_mask: string(hash["accountNumber"]).last(4),
        legal_business_name: string(hash["legalBusinessName"]), status: string(hash["status"]), type: string(hash["type"])
      )
    end

    def object(value)
      value.is_a?(Hash) ? value : malformed!
    end

    def string(value)
      value.is_a?(String) && !value.empty? ? value : malformed!
    end

    def optional_string(value)
      value.nil? ? nil : string(value)
    end

    def uuid(value)
      value.is_a?(String) && value.match?(UUID) ? value : malformed!
    end

    def member(value, allowed)
      allowed.include?(value) ? value : malformed!
    end

    def minor_units(value)
      malformed! unless value.is_a?(Integer) || value.is_a?(BigDecimal)
      minor = value * 100
      malformed! unless minor.finite? && minor == minor.to_i
      minor.to_i
    end

    def time(value)
      Time.iso8601(string(value))
    rescue ArgumentError
      malformed!
    end

    def approval_review_time(review)
      uuid(review["reviewerUserId"])
      timestamp = string(review["reviewedAt"])
      malformed! unless timestamp.end_with?("Z")

      time(timestamp)
    end

    def optional_date(value)
      value.nil? ? nil : Date.iso8601(string(value))
    rescue Date::Error
      malformed!
    end

    def optional_integer(value)
      value.nil? || value.is_a?(Integer) ? value : malformed!
    end

    def optional_boolean(value)
      [nil, true, false].include?(value) ? value : malformed!
    end

    def malformed!
      raise MercuryClient::Malformed, "Mercury response is malformed"
    end
  end
end
