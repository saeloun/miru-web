# frozen_string_literal: true

class Api::V1::PayrollMercuryUsdPaymentsController < Api::V1::PayrollBaseController
  before_action :set_payroll_run

  def index
    authorize @payroll_run, :mercury_payments?
    render json: { mercury_usd_payments: payment.review }
  end

  def create
    authorize @payroll_run, :manage_mercury?
    payout = payment.link!(actor: current_user, employment_id: params[:employment_id], recipient_id: params[:recipient_id].to_s)
    render json: { payout_id: payout.id.to_s, mercury_usd_payments: payment.review }, status: 201
  end

  def submit
    authorize @payroll_run, :manage_mercury?
    payment.submit!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review }
  end

  def refresh
    authorize @payroll_run, :mercury_payments?
    payment.refresh!(actor: current_user, payout_id: params[:id])
    render json: { mercury_usd_payments: payment.review }
  end

  private

    def payment
      Payroll::MercuryUsdPayment.new(@payroll_run)
    end
end
