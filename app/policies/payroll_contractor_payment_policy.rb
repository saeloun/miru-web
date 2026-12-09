# frozen_string_literal: true

class PayrollContractorPaymentPolicy < ApplicationPolicy
  def index?
    payroll.index? && payroll.roles.where(name: "owner").exists?
  end

  alias create? index?
  alias sync? index?

  def destroy?
    index? && record.is_a?(PayrollContractorPayment) && record.company_id == user.current_workspace_id
  end

  private

    def payroll
      @payroll ||= PayrollRunPolicy.new(user, PayrollRun)
    end
end
