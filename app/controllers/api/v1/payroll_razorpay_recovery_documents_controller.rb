# frozen_string_literal: true

class Api::V1::PayrollRazorpayRecoveryDocumentsController < Api::V1::PayrollBaseController
  before_action :set_payroll_run

  rescue_from ActiveRecord::RecordNotFound do
    render json: { errors: "Recovery evidence not found" }, status: 404
  end
  rescue_from ActionController::ParameterMissing do
    render json: { errors: "Provide recovery evidence in the review_evidence field" }, status: 400
  end

  def index
    authorize @payroll_run, :record_razorpay_credit?
    render json: evidence.list(actor: current_user, payout_id: params[:razorpay_payout_id])
  end

  def create
    authorize @payroll_run, :record_razorpay_credit?
    input = params.expect(review_evidence: [:expected_digest, :kind, :reference, :idempotency_key, :file])
    document = evidence.record!(actor: current_user, payout_id: params[:razorpay_payout_id],
      expected_digest: input[:expected_digest], kind: input[:kind], reference: input[:reference],
      idempotency_key: input[:idempotency_key], file: input[:file])
    render json: { recovery_document: { id: document.id.to_s, kind: document.kind } }, status: 201
  end

  def show
    authorize @payroll_run, :record_razorpay_credit?
    bytes, type = evidence.read!(actor: current_user, payout_id: params[:razorpay_payout_id], document_id: params[:id])
    with_download_workspace do
      authorize @payroll_run.reload, :record_razorpay_credit?
      response.headers["X-Content-Type-Options"] = "nosniff"
      filename = "recovery-evidence.#{Payroll::BillingEvidence::TYPES.fetch(type)}"
      send_data bytes, type:, filename:, disposition: "attachment"
    end
  end

  private

    def evidence
      Payroll::RazorpayRecoveryEvidence.new(@payroll_run)
    end
end
