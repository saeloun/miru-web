# frozen_string_literal: true

class Api::V1::PayrollRazorpayPayoutsController < Api::V1::PayrollBaseController
  before_action :set_payroll_run

  def index
    authorize @payroll_run, :razorpay_payouts?
    render_review
  end

  def validate_account
    authorize @payroll_run, :manage_razorpay_payouts?
    workflow.validate!(actor: current_user, employment_id: params[:employment_id], expected_digest: params[:expected_digest])
    render_review
  end

  def confirm_name
    authorize @payroll_run, :manage_razorpay_payouts?
    workflow.confirm_name!(actor: current_user, payout_id: params[:id], expected_digest: params[:expected_digest])
    render_review
  end

  def submit
    authorize @payroll_run, :manage_razorpay_payouts?
    workflow.submit!(actor: current_user, payout_id: params[:id], expected_digest: params[:expected_digest])
    render_review
  end

  def refresh
    authorize @payroll_run, :manage_razorpay_payouts?
    workflow.refresh!(actor: current_user, payout_id: params[:id], expected_digest: params[:expected_digest])
    render_review
  end

  def match_payout
    authorize @payroll_run, :manage_razorpay_payouts?
    input = params.expect(payload: [:expected_digest, :provider_payout_id])
    workflow.match_payout!(actor: current_user, payout_id: params[:id], expected_digest: input[:expected_digest],
      provider_payout_id: input[:provider_payout_id])
    render_review
  end

  def record_credit
    authorize @payroll_run, :record_razorpay_credit?
    credit = params.expect(razorpay_credit: [:expected_digest, :amount, :credited_on, :reference])
    Payroll::RazorpayCredit.new(@payroll_run).record!(actor: current_user, payout_id: params[:id],
      expected_digest: credit[:expected_digest], amount: credit[:amount], credited_on: credit[:credited_on], reference: credit[:reference])
    render_review
  end

  private

    def workflow
      @workflow ||= Payroll::RazorpaySalary.new(@payroll_run)
    end

    def render_review
      permissions = policy(@payroll_run)
      render json: { razorpay_salary: workflow.review(actor: current_user).merge(permissions: {
        manage: permissions.manage_razorpay_payouts?, record_credit: permissions.record_razorpay_credit?,
        authorize_replacement: permissions.authorize_razorpay_replacement?
      }) }
    end
end
