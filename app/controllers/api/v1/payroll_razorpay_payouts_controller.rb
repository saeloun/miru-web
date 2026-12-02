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

  private

    def workflow
      @workflow ||= Payroll::RazorpaySalary.new(@payroll_run)
    end

    def render_review
      render json: { razorpay_salary: workflow.review }
    end
end
