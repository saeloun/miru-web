# frozen_string_literal: true

class Payroll::ConsultantReview
  class InvalidInput < StandardError; end

  def self.period(month, cutoff, today:)
    raise InvalidInput, "Choose a payroll month" unless month.is_a?(String) && month.match?(/\A\d{4}-\d{2}\z/)
    raise InvalidInput, "Choose a cutoff date" unless cutoff.is_a?(String) && cutoff.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    start = Date.iso8601("#{month}-01")
    date = Date.iso8601(cutoff)
    unless (1900..2099).cover?(start.year) && start <= today.beginning_of_month && date >= start && date <= today
      raise InvalidInput, "Month and cutoff must be valid and not in the future"
    end
    [start, date]
  rescue Date::Error
    raise InvalidInput, "Invalid month or cutoff date"
  end

  def initialize(employment:, month:, cutoff:, inputs: {}, sources: nil)
    @employment, @month, @cutoff, @inputs = employment, month, cutoff, inputs
    @company = sources ? sources.company : employment.company
    @sources = sources || Payroll::ConsultantSources.new(company: @company, employments: [employment], month:)
    @finish = month.end_of_month
  end

  def process(include_expenses: true, include_pto: true)
    Payroll::Entitlement.require!(@company.id)
    terms = service_period.terms
    warnings = []
    work = work_summary(warnings)
    working_days = work[:hours] / 8 if work[:hours]
    leave_hours = leave_summary(@sources.leave_durations(@employment.user_id, service_dates), warnings)
    pto = Payroll::PtoFacts.new(@employment, month: @month, sources: @sources).call if include_pto
    unpaid = approved_unpaid_hours(pto)
    warnings.concat(pto.fetch("blockers")) if pto
    covered = approved_covered_hours(work[:covered], pto)
    expected, fee = calculate_fee(terms, covered, unpaid, warnings, pto:)
    {
      employment_id: @employment.id, consultant_name: @employment.user.full_name,
      month: @month.strftime("%Y-%m"), cutoff: @cutoff.iso8601, compensation_id: terms&.id,
      legal_entity_name: terms&.legal_entity_name, payment_source: terms&.payment_source,
      monthly_fee: money(terms&.monthly_fee), period_base_fee: money(service_period.fee), service_fee_review: service_period.binding,
      configured_monthly_fee: money(terms&.monthly_fee), expected_hours: money(expected), recorded_hours: money(work[:hours]&.round(4)),
      approved_work_hours: money(work[:approved]&.round(4)), unresolved_work_hours: money(work[:unresolved]&.round(4)),
      not_required_work_hours: money(work[:not_required]&.round(4)),
      pending_work_hours: money(work[:pending]&.round(4)), rejected_work_hours: money(work[:rejected]&.round(4)),
      working_days: money(working_days&.round(4)), recorded_timeoff_hours: money(leave_hours),
      approved_paid_hours: pto&.fetch("paid_hours", nil), opening_pto_hours: pto&.fetch("opening_hours", nil),
      closing_pto_hours: pto&.fetch("closing_hours", nil), advance_pto_hours: pto&.fetch("advance_hours", nil),
      accrued_pto_hours: pto&.fetch("accrued_hours", nil), deferred_pto_hours: pto&.fetch("deferred_hours", nil),
      unresolved_pto_hours: pto&.fetch("unresolved_hours", nil), pto:,
      confirmed_unpaid_hours: money(unpaid), unpaid_reason: @inputs[:unpaid_reason], fee_estimate: money(fee),
      withholding: nil, warnings:, payment_ready: false, claims_reserved: false
    }.merge(include_expenses ? reimbursement_summary(fee, warnings) : {})
  end

  def uncovered_work_minutes
    warnings = []
    terms = service_period.terms
    expected = expected_hours(warnings) if terms
    return 0.to_d if expected.nil?

    minutes = work_minutes(warnings) || {}
    [expected * 60 - minutes.fetch("approved", 0.to_d) - minutes.fetch("not_required", 0.to_d), 0.to_d].max
  end

  private

    def approved_unpaid_hours(pto)
      return confirmed_unpaid_hours unless pto&.fetch("policy_id", nil)

      unpaid = pto.fetch("unpaid_hours").to_d
      if @inputs[:confirmed_unpaid_hours].present? && @inputs[:confirmed_unpaid_hours].to_d != unpaid
        raise InvalidInput, "Unpaid hours come from approved PTO decisions; refresh instead of overriding the ledger"
      end
      unpaid
    end

    def approved_covered_hours(covered, pto)
      return covered unless pto&.fetch("policy_id", nil) && covered

      covered += pto.fetch("paid_hours").to_d + pto.fetch("deferred_hours").to_d
      covered + pto.fetch("waived_hours").to_d
    end

    def leave_summary(minutes, warnings)
      if minutes.any?(&:negative?)
        warnings << "invalid_timeoff_duration"
        return nil
      end
      hours = minutes.sum(0.to_d) / 60
      warnings << "timeoff_requires_review" if hours.positive?
      hours
    end

    def work_summary(warnings)
      zero = 0.to_d
      hours = work_minutes(warnings)&.transform_values { |minutes| minutes / 60 }
      return {} unless hours

      approved = hours.fetch("approved", zero)
      not_required = hours.fetch("not_required", zero)
      unresolved = hours.except("approved", "not_required").values.sum(zero)
      warnings << "work_requires_review" if unresolved.positive? || not_required.positive?
      { hours: hours.values.sum(zero), approved:, not_required:, unresolved:, covered: approved + not_required,
        pending: hours.fetch("pending_review", zero), rejected: hours.fetch("rejected", zero) }
    end

    def work_minutes(warnings)
      entries = @sources.work(@employment.user_id, service_dates)
      if entries.any? { |_status, minutes| !minutes.finite? || minutes.negative? }
        warnings << "invalid_work_duration"
        return nil
      end
      entries.group_by(&:first).transform_values do |rows|
        rows.sum(0.to_d) { |_status, minutes| minutes.to_s.to_d }
      end
    end

    def confirmed_unpaid_hours
      value = @inputs[:confirmed_unpaid_hours].presence || "0"
      unless value.is_a?(String) && value.match?(/\A\d{1,6}(\.\d{1,2})?\z/)
        raise InvalidInput, "Unpaid hours must be a nonnegative decimal with up to two places"
      end
      unpaid = value.to_d
      reason = @inputs[:unpaid_reason]
      if unpaid.positive? && (!reason.is_a?(String) || reason.strip.empty? || reason.length > 1000)
        raise InvalidInput, "Provide the reason for confirmed unpaid hours"
      end
      unpaid
    end

    def calculate_fee(terms, covered, unpaid, warnings, pto:)
      unless terms
        warnings << "missing_terms"
        raise InvalidInput, "Configure terms before entering unpaid hours" if unpaid.positive?

        return [nil, nil]
      end
      expected = expected_hours(warnings)
      return [nil, nil] if expected.nil?

      basis, deducted = fee_quantities(expected, unpaid, pto)
      raise InvalidInput, "Unpaid hours cannot exceed expected hours" if deducted > basis

      warnings.concat(fee_warnings(expected, covered, unpaid))
      warnings << "service_fee_review_required" if service_period.required? && !service_period.current_review
      blocking = %w[missing_service_dates partial_service terms_changed_during_month zero_expected_hours]
      blocking -= %w[partial_service terms_changed_during_month] if service_period.current_review
      fee = (service_period.fee * (basis - deducted) / basis).round(2) if service_period.fee && service_period.blockers.empty? && (warnings & blocking).empty?
      [expected, fee]
    end

    def fee_quantities(expected, unpaid, pto)
      return [expected, unpaid] unless pto&.fetch("policy_id", nil)

      [expected * 60, pto.fetch("unpaid_minutes").to_d]
    end

    def fee_warnings(expected, covered, unpaid)
      warnings = []
      warnings << "missing_service_dates" if @employment.joined_at.nil?
      warnings << "partial_service" if @employment.joined_at&.between?(@month + 1, @finish) || @employment.resigned_at&.between?(@month, @finish - 1)
      warnings << "terms_changed_during_month" if @sources.terms_changed?(@employment.id)
      warnings << "zero_expected_hours" if expected.zero?
      warnings << "unexplained_hours" if covered && (expected - covered - unpaid).round(4).positive?
      warnings
    end

    def reimbursement_summary(fee, warnings)
      eligible, excluded, selected_ids, reimbursements = selected_reimbursements
      warnings << "expense_review_required" if excluded.any?
      total = if service_period.terms&.payment_source == "us_mercury"
        fee if reimbursements.zero?
      else
        fee + reimbursements if fee
      end
      { reimbursement_total: money(reimbursements), total_estimate: money(total),
        eligible_expenses: eligible.map { |expense| expense_details(expense) },
        excluded_expenses: excluded, selected_expense_ids: selected_ids }
    end

    def selected_reimbursements
      eligible, excluded = expense_candidates
      selected_ids = expense_ids
      unless (selected_ids - eligible.map(&:id)).empty?
        raise InvalidInput, "Selected claims are no longer eligible; refresh the preview"
      end
      selected = eligible.select { |expense| selected_ids.include?(expense.id) }
      [eligible, excluded, selected_ids, selected.sum(0.to_d, &:amount)]
    end

    def service_dates
      @service_dates ||= [@month, @employment.joined_at || @month].max..[@finish, @employment.resigned_at || @finish].min
    end

    def expected_hours(warnings)
      warnings.concat(service_period.blockers)
      return nil if service_period.blockers.include?("holiday_date_requires_review")

      service_period.expected_minutes / 60
    end

    def service_period
      @service_period ||= Payroll::ServicePeriod.new(@employment, month: @month, sources: @sources)
    end

    def expense_candidates
      zone = @company.resolved_time_zone
      cutoff_time = zone.local(@cutoff.year, @cutoff.month, @cutoff.day).end_of_day
      claims = @company.expenses.kept.where(user_id: @employment.user_id).where("date <= ?", @cutoff).includes(:receipts_attachments)
      candidates = claims.where(status: :approved, paid_at: nil).or(claims.where(id: own_settled_expense_ids)).order(:date, :id)
      eligible = []
      excluded = Hash.new(0)
      reserved = reserved_expense_ids(candidates)
      candidates.each do |expense|
        reason = exclusion_reason(expense, reserved, cutoff_time)
        reason ? excluded[reason] += 1 : eligible << expense
      end
      [eligible, excluded]
    end

    def exclusion_reason(expense, reserved, cutoff_time)
      if reserved.include?(expense.id)
        "reserved_by_payroll"
      elsif expense.approved_at.nil?
        "unknown_approval_time"
      elsif expense.approved_at > cutoff_time
        "approved_after_cutoff"
      elsif expense.currency != "INR"
        "foreign_currency"
      elsif !expense.amount.finite? || !expense.amount.positive?
        "invalid_amount"
      end
    end

    def own_settled_expense_ids
      return [] unless @inputs[:own_run_id]

      PayrollExpenseReservation.active.where(payroll_run_id: @inputs[:own_run_id]).where.not(settled_at: nil).pluck(:expense_id)
    end

    def reserved_expense_ids(candidates)
      PayrollExpenseReservation.active.where(expense_id: candidates.map(&:id))
        .where.not(payroll_run_id: @inputs[:own_run_id]).pluck(:expense_id)
    end

    def expense_ids
      ids = @inputs[:expense_ids] || []
      unless ids.is_a?(Array) && ids.size <= 100 && ids.all? { |id| id.to_s.match?(/\A[1-9]\d*\z/) }
        raise InvalidInput, "Select valid reimbursement claims"
      end
      ids = ids.map(&:to_i)
      raise InvalidInput, "Select each reimbursement only once" unless ids.uniq.size == ids.size

      ids
    end

    def money(value)
      value&.to_s("F")
    end

    def expense_details(expense)
      { id: expense.id, date: expense.date.iso8601, description: expense.description, currency: expense.currency,
        amount: money(expense.amount), approved_at: expense.approved_at.iso8601, receipt_count: expense.receipts.size,
        source_reference: Payroll::ClaimReference.for(expense) }
    end
end
