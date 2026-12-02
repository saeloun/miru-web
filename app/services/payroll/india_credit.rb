# frozen_string_literal: true

module Payroll
  module IndiaCredit
    MONEY_FORMAT = /\A\d{1,12}(?:\.\d{1,2})?\z/

    module_function

    def attributes(run, amount:, credited_on:, reference:)
      normalized = reference.is_a?(String) ? reference.unicode_normalize(:nfkc).gsub(/[[:space:]]/, "").upcase : ""
      unless normalized.length.between?(1, 200) && !normalized.match?(/[\x00-\x1f\x7f]/)
        raise MercuryPayment::Blocked.new("credit_reference_invalid")
      end
      { amount_minor: amount_minor(amount), credited_on: credit_date(run, credited_on), reference: normalized,
        reference_digest: reference_digest(normalized) }
    end

    def settle!(run, employment, line, revision_id: nil)
      entries = line.fetch("reimbursements").filter_map do |entry|
        id = ClaimReference.expense_id(entry["source_reference"])
        [id, entry] if id
      end.sort_by(&:first)
      reservations = PayrollExpenseReservation.active.where(company_id: run.company_id, payroll_run_id: run.id,
        employment_id: employment.id).order(:expense_id).lock.to_a
      unless reservations.map(&:expense_id) == entries.map(&:first)
        raise Workflow::Conflict, "Reserved reimbursements differ from the approved report"
      end

      reservations.zip(entries).each do |reservation, (_id, entry)|
        raise Workflow::Conflict, "A reserved reimbursement changed" unless reservation.amount_minor == entry["amount_minor"]
        if revision_id && reservation.payroll_revision_id != revision_id
          raise Workflow::Conflict, "A reimbursement belongs to another payroll revision"
        end
        next if reservation.settled_at

        settle_reservation!(run, employment, reservation, entry)
      end
      PtoRecovery.settle!(run, employment.id)
    end

    def amount_minor(amount)
      raise MercuryPayment::Blocked.new("credit_amount_invalid") unless amount.is_a?(String) && amount.match?(MONEY_FORMAT)

      minor = (BigDecimal(amount) * 100).to_i
      raise MercuryPayment::Blocked.new("credit_amount_invalid") unless minor.positive?
      minor
    end
    private_class_method :amount_minor

    def credit_date(run, value)
      unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        raise MercuryPayment::Blocked.new("credit_date_invalid")
      end
      date = Date.iso8601(value)
      if date > run.company.resolved_time_zone.today || date < run.period
        raise MercuryPayment::Blocked.new("credit_date_invalid")
      end
      date
    rescue Date::Error
      raise MercuryPayment::Blocked.new("credit_date_invalid")
    end
    private_class_method :credit_date

    def reference_digest(value)
      # Session-key rotation must not make a recorded bank transfer look new.
      key = ActiveRecord::Encryption.config.deterministic_key
      unless key.is_a?(String) && key.present?
        raise ActiveRecord::Encryption::Errors::Configuration, "A stable payroll reference key is required"
      end
      OpenSSL::HMAC.hexdigest("SHA256", key, "payroll_india_credit_reference:v1:#{value}")
    end
    private_class_method :reference_digest

    def settle_reservation!(run, employment, reservation, entry)
      expense = reservation.expense
      expense.lock!
      unless ClaimReference.current?(run, expense, entry["source_reference"], employment)
        raise Workflow::Conflict, "A reserved reimbursement changed; reconcile it before recording credit"
      end
      expense.mark_paid!(payroll_reservation: reservation)
      reservation.update!(settled_at: Time.current)
    end
    private_class_method :settle_reservation!
  end
end
