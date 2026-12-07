# frozen_string_literal: true

class Api::V1::PayrollMercuryUsdPaymentsController < Api::V1::PayrollBaseController
  RECOVERY_CONFLICTS = %w[pre_network_dispatch_unavailable pre_network_dispatch_changed submission_uncertain connection_changed].freeze
  MAX_ID = 9_223_372_036_854_775_807
  RESUME_TOKEN = /\A[A-Za-z0-9+\/=_-]{32,1024}\z/

  wrap_parameters false
  before_action :validate_pre_network_request, only: [:verify_undispatched, :resume_original]
  before_action :set_payroll_run

  def index
    authorize @payroll_run, :mercury_payments?
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  def create
    authorize @payroll_run, :manage_mercury?
    payout = payment.link!(actor: current_user, employment_id: params[:employment_id], recipient_id: params[:recipient_id].to_s)
    render json: { payout_id: payout.id.to_s, mercury_usd_payments: payment.review(actor: current_user) }, status: 201
  end

  def submit
    authorize @payroll_run, :manage_mercury?
    payment.submit!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  def release
    authorize @payroll_run, :manage_mercury?
    payment.release!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  def release_rejected
    authorize @payroll_run, :manage_mercury?
    payment.verify_rejection_and_release!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  def verify_undispatched
    authorize @payroll_run, :manage_mercury?
    token = payment.verify_pre_network!(actor: current_user, payout_id: params[:id])
    render json: { resume_token: token }
  end

  def resume_original
    authorize @payroll_run, :manage_mercury?
    payout = payment.resume_pre_network!(actor: current_user, payout_id: params[:id], receipt: request.request_parameters.fetch("resume_token"))
    render json: { payout_id: payout.id.to_s, mercury_usd_payments: payment.review(actor: current_user) }
  rescue Payroll::MercuryPayment::Blocked => error
    raise unless error.codes.one? && RECOVERY_CONFLICTS.include?(error.codes.first)

    render json: { errors: "This action is blocked", codes: error.codes }, status: 409
  end

  def refresh
    authorize @payroll_run, :mercury_payments?
    payment.refresh!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  def reconcile
    authorize @payroll_run, :manage_mercury?
    payment.reconcile!(actor: current_user, payout_id: params[:id], request_id: params[:request_id],
      discover: [true, "true"].include?(params[:discover]))
    render json: { mercury_usd_payments: payment.review(actor: current_user) }
  end

  private

    def validate_pre_network_request
      body = request.request_parameters
      resume = action_name == "resume_original"
      permitted = resume ? %w[company_id resume_token] : %w[company_id]
      ids = request.path_parameters.values_at(:payroll_run_id, :id) + [body["company_id"]]
      token = body["resume_token"]
      return if request.media_type == "application/json" && request.query_parameters.empty? && body.keys.sort == permitted &&
        ids.all? { |id| canonical_id?(id) } && (!resume || (token.is_a?(String) && token.match?(RESUME_TOKEN)))

      render json: { errors: "Invalid ACH recovery request" }, status: 400
    end

    def canonical_id?(value)
      (value.is_a?(String) || value.is_a?(Integer)) && value.to_s.match?(/\A[1-9]\d{0,18}\z/) && value.to_i <= MAX_ID
    end

    def payment
      Payroll::MercuryUsdPayment.new(@payroll_run)
    end
end
