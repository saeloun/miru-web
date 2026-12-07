# frozen_string_literal: true

class Api::V1::PayrollRazorpayRecoveryDocumentsController < Api::V1::PayrollBaseController
  before_action :set_payroll_run

  rescue_from ActiveRecord::RecordNotFound do
    render json: { errors: "Recovery evidence not found" }, status: 404
  end
  rescue_from ActionController::ParameterMissing do
    message = if action_name.in?(%w[replacement_approval authorize_replacement prepare_replacement])
      "Provide the replacement_approval field"
    elsif action_name.in?(%w[submit_replacement readback_replacement record_replacement_credit])
      "Provide the payload field"
    else
      "Provide recovery evidence in the review_evidence field"
    end
    render json: { errors: message }, status: 400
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

  def record_bank_return
    authorize @payroll_run, :record_razorpay_credit?
    input = params.expect(bank_return: [:expected_digest, :amount, :returned_on, :reference])
    entry = evidence.record_bank_return!(actor: current_user, payout_id: params[:razorpay_payout_id], document_id: params[:id],
      expected_digest: input[:expected_digest], amount: input[:amount], returned_on: input[:returned_on], reference: input[:reference])
    render json: { bank_return: { id: entry.id.to_s, amount_minor: entry.amount_minor } }, status: 201
  end

  def confirm_full_return
    authorize @payroll_run, :record_razorpay_credit?
    input = params.expect(return_review: [:expected_digest, :reason])
    review = evidence.confirm_full_return!(actor: current_user, payout_id: params[:razorpay_payout_id],
      expected_digest: input[:expected_digest], reason: input[:reason])
    render json: { return_review: { id: review.id.to_s } }, status: 201
  end

  def replacement_approval
    authorize @payroll_run, :authorize_razorpay_replacement?
    input = params.expect(replacement_approval: [:expected_digest])
    status = evidence.replacement_approval_status(actor: current_user, payout_id: params[:razorpay_payout_id], expected_digest: input[:expected_digest])
    render json: { replacement_approval: status }
  end

  def authorize_replacement
    authorize @payroll_run, :authorize_razorpay_replacement?
    input = params.expect(replacement_approval: [:expected_digest])
    command = { actor: current_user, payout_id: params[:razorpay_payout_id], expected_digest: input[:expected_digest] }
    evidence.bind_replacement_revision!(**command)
    render json: { replacement_approval: evidence.replacement_approval_status(**command) }
  end

  def prepare_replacement
    authorize @payroll_run, :authorize_razorpay_replacement?
    input = params.expect(replacement_approval: [:approval_id, :expected_digest])
    preparation = evidence.prepare_replacement!(actor: current_user, payout_id: params[:razorpay_payout_id],
      approval_id: input[:approval_id], expected_digest: input[:expected_digest])
    render json: { replacement_preparation: { id: preparation.reference, status: "prepared" } }
  end

  def submit_replacement
    authorize @payroll_run, :authorize_razorpay_replacement?
    input = params.expect(payload: [:preparation_id, :expected_digest])
    dispatch = replacement_dispatch.submit!(actor: current_user, payout_id: params[:razorpay_payout_id],
      preparation_reference: input[:preparation_id], expected_digest: input[:expected_digest])
    render json: { replacement_dispatch: { status: dispatch.status } }
  end

  def readback_replacement
    authorize @payroll_run, :authorize_razorpay_replacement?
    input = params.expect(payload: [:preparation_id])
    dispatch = replacement_dispatch.readback!(actor: current_user, payout_id: params[:razorpay_payout_id],
      preparation_reference: input[:preparation_id])
    render json: { replacement_dispatch: { status: dispatch.status } }
  end

  def record_replacement_credit
    authorize @payroll_run, :record_razorpay_credit?
    input = params.expect(payload: [:preparation_id, :expected_digest, :amount, :credited_on, :reference, :file])
    Payroll::RazorpayReplacementCreditEvidence.new(@payroll_run).record!(actor: current_user, payout_id: params[:razorpay_payout_id],
      preparation_reference: input[:preparation_id], expected_digest: input[:expected_digest], amount: input[:amount],
      credited_on: input[:credited_on], reference: input[:reference], file: input[:file])
    render json: { replacement_credit: { status: "recorded" } }
  end

  private

    def evidence
      Payroll::RazorpayRecoveryEvidence.new(@payroll_run)
    end

    def replacement_dispatch
      Payroll::RazorpayReplacementDispatch.new(@payroll_run)
    end
end
