# frozen_string_literal: true

class Api::V1::PayrollContractorPaymentsController < Api::V1::PayrollBaseController
  rescue_from Payroll::ContractorPayments::Blocked do |error|
    body = { errors: "This action is blocked", codes: error.codes }
    body[:contractor_payments] = workflow.review if error.codes.include?("already_paid")
    render json: body, status: 422
  end
  rescue_from Payroll::ContractorPayments::OutcomeUnknown do
    render json: {
      contractor_payments: workflow.review,
      errors: "RazorpayX Payroll has not confirmed this payment",
      codes: ["submission_outcome_unknown"]
    }, status: 409
  end

  def index
    authorize PayrollContractorPayment, :index?
    render json: { contractor_payments: workflow.review }
  end

  def create
    authorize PayrollContractorPayment, :create?
    payment = params.expect(contractor_payment: [:employment_id, :amount, :tax, :purpose, :execute_on, :remarks])
    workflow.create!(actor: current_user, employment_id: payment[:employment_id], amount: payment[:amount],
      tax: payment[:tax], purpose: payment[:purpose], execute_on: payment[:execute_on], remarks: payment[:remarks])
    render json: { contractor_payments: workflow.review }, status: 201
  end

  def destroy
    authorize company_payment, :destroy?
    workflow.delete!(actor: current_user, id: company_payment.id)
    render json: { contractor_payments: workflow.review }
  end

  def sync
    authorize PayrollContractorPayment, :sync?
    render json: { contractor_payments: workflow.sync!(actor: current_user) }
  end

  private

    def workflow
      @workflow ||= Payroll::ContractorPayments.new(Company.find(payroll_workspace_id))
    end

    def company_payment
      @company_payment ||= PayrollContractorPayment.find_by!(id: params[:id], company_id: payroll_workspace_id)
    end
end
