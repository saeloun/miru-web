# frozen_string_literal: true

class PayrollRunPolicy < ApplicationPolicy
  attr_reader :workspace_id

  def initialize(user, record)
    super
    @workspace_id = user.current_workspace_id
  end

  def index?
    Payroll::Entitlement.enabled?(workspace_id) && active_member? && roles.exists?
  end

  def show?
    index? && record.company_id == workspace_id &&
      (roles.where(name: "owner").exists? || record.accounts_reviewer_id == user.id)
  end

  alias_method :preflight?, :show?
  alias_method :preparation?, :show?
  alias_method :approvals?, :show?
  alias_method :mercury_payments?, :show?
  alias_method :split_arrangements?, :show?
  alias_method :india_handoffs?, :show?
  alias_method :razorpay_payouts?, :show?
  alias_method :profile_completion_requests?, :show?

  def create?
    index? && roles.where(name: %w[owner admin]).exists?
  end

  def revisions?
    index? && record.company_id == workspace_id && record.accounts_reviewer_id == user.id
  end

  def manage_mercury?
    show? && roles.where(name: "owner").exists?
  end

  def manage_mercury_connection?
    index? && roles.where(name: "owner").exists?
  end

  def manage_india_handoffs?
    show? && roles.where(name: "owner").exists?
  end

  def manage_razorpay_payouts?
    show? && roles.where(name: "owner").exists?
  end

  def authorize_razorpay_replacement?
    manage_razorpay_payouts? && record.final_reviewer_id == user.id
  end

  def record_india_credit?
    show? && record.accounts_reviewer_id == user.id
  end
  alias_method :record_razorpay_credit?, :record_india_credit?

  def roles
    user.roles.where(resource_type: "Company", resource_id: workspace_id, name: %w[owner admin book_keeper])
  end

  def active_member?
    workspace_id.present? && User.kept.exists?(id: user.id, current_workspace_id: workspace_id) &&
      Employment.kept.where(user_id: user.id, company_id: workspace_id, joined_at: ..Date.current)
        .where("resigned_at IS NULL OR resigned_at >= ?", Date.current).exists?
  end

  class Scope
    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      policy = PayrollRunPolicy.new(@user, PayrollRun)
      return @scope.none unless policy.index?

      company_runs = @scope.where(company_id: policy.workspace_id)
      policy.roles.where(name: "owner").exists? ? company_runs : company_runs.where(accounts_reviewer_id: @user.id)
    end
  end
end
