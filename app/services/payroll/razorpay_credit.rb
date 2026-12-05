# frozen_string_literal: true

module Payroll
  class RazorpayCredit
    def initialize(run)
      @run = run
    end

    def record!(actor:, payout_id:, expected_digest:, amount:, credited_on:, reference:)
      Entitlement.require!(@run.company_id)
      @run.with_lock do
        authorize!(actor)
        current = @run.current_revision
        raise Workflow::Conflict, "Revision changed; reload before recording credit" unless current && current.digest == expected_digest

        payout = find_payout!(payout_id)
        values = IndiaCredit.attributes(@run, amount:, credited_on:, reference:)
        line = approved_line!(payout, values)
        credit = find_or_record!(payout, actor, values)
        settle_if_needed!(payout, line, current) if payout.payout_status == "processed"
        credit
      end
    rescue ActiveRecord::RecordNotUnique
      raise Workflow::Conflict, "Credit reference conflicts with a recorded transfer", cause: nil
    end

    private

      def authorize!(actor)
        return if actor && actor.id == @run.accounts_reviewer_id && @run.eligible_actor?(actor, "accounts") &&
          User.kept.exists?(id: actor.id, current_workspace_id: @run.company_id)

        raise Workflow::NotAuthorized, "The assigned active accounts reviewer in this workspace is required"
      end

      def find_payout!(id)
        if !(id.is_a?(Integer) || (id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/))) ||
            !id.to_i.between?(1, 9_223_372_036_854_775_807)
          blocked!("payout_id_invalid")
        end
        PayrollRazorpayPayout.open.where(company_id: @run.company_id, payroll_run_id: @run.id).lock.find(id)
      end

      def approved_line!(payout, values)
        line = line_for(payout.payroll_revision, payout)
        unless ConsultantInvoiceIssue.revision_intact?(@run, payout.payroll_revision) &&
            @run.currency == "INR" && line && line["currency"] == "INR" &&
            line["pay_type"] == "consultant" && payout.amount_minor == line.dig("amounts", "net_minor")
          blocked!("credit_payout_line_changed")
        end
        blocked!("credit_amount_mismatch") unless values[:amount_minor] == payout.amount_minor
        if !payout.submitted_at ||
            values[:credited_on] < payout.submitted_at.in_time_zone(@run.company.resolved_time_zone).to_date
          blocked!("credit_date_invalid")
        end

        line
      end

      def find_or_record!(payout, actor, values)
        existing = payout.bank_credit
        if existing
          unless existing.reference_digest == values[:reference_digest] &&
              existing.amount_minor == values[:amount_minor] && existing.credited_on == values[:credited_on]
            raise Workflow::Conflict, "Credit conflicts with the recorded transfer"
          end
          return existing
        end

        require_processed_live_payout!(payout)
        payout.create_bank_credit!(**values, company_id: @run.company_id, actor:)
      end

      def require_processed_live_payout!(payout)
        unless payout.payout_status == "processed" && payout.settled_at.present? &&
            payout.razorpay_payout_id.present? && payout.validated_fund_account_id.present?
          blocked!("credit_payout_not_processed")
        end
        source = @run.company.payments_providers.find_by(name: PaymentsProvider::RAZORPAY_PROVIDER)
        unless RazorpayWrites.environment_for(source&.key_id) == "live" && payout.source_matches?(source)
          blocked!("razorpay_credit_requires_live_source")
        end
      end

      def settle_if_needed!(payout, line, current)
        return if payout.credit_settled_at
        retained = line_for(current, payout)
        return unless retained && IndiaHandoff.line_digest(line) == IndiaHandoff.line_digest(retained)

        PayrollExpenseReservation.transaction(requires_new: true) do
          IndiaCredit.settle!(@run, payout.employment, line, revision_id: payout.payroll_revision_id)
          payout.update!(credit_settled_at: Time.current)
        end
      rescue Workflow::Conflict, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid
        # Keep actual bank credit available while the Accounts reviewer resolves local settlement.
        payout.reload
      end

      def line_for(revision, payout)
        revision.payroll_payload.fetch("lines").find { |line| line["employment_id"] == payout.employment_id }
      end

      def blocked!(code)
        raise MercuryPayment::Blocked.new(code)
      end
  end
end
