# frozen_string_literal: true

class EmployeeRecordPolicy < ApplicationPolicy
  STAFF_ROLES = %w[owner admin manager employee book_keeper].freeze

  def index?(today: workspace_today)
    active_employments(today:).where(user_id: user.id).exists? &&
      User.kept.exists?(id: user.id, current_workspace_id: workspace_id) && staff_roles(user.id).exists?
  end

  def show?
    index? && record.company_id == workspace_id && visible_employments.where(id: record.id).exists? &&
      staff_roles(record.user_id).exists? && (manage? || record.user_id == user.id)
  end
  alias_method :update?, :show?

  def manage?(today: workspace_today)
    index?(today:) && staff_roles(user.id).where(name: %w[owner admin]).exists?
  end

  def review_history?
    manage? && record.company_id == workspace_id && staff_roles(record.user_id).exists?
  end

  def active_employments(today: workspace_today)
    Employment.kept.joins(:user).merge(User.kept).where(company_id: workspace_id)
      .where("joined_at IS NULL OR joined_at <= ?", today)
      .where("resigned_at IS NULL OR resigned_at >= ?", today)
  end

  def visible_employments
    return active_employments unless manage?

    Employment.kept.joins(:user).merge(User.kept).where(company_id: workspace_id)
      .where("resigned_at IS NULL OR resigned_at >= ?", workspace_today)
  end

  private

    def workspace_id
      user.current_workspace_id
    end

    def workspace_today
      Company.find_by(id: workspace_id)&.resolved_time_zone&.today || Date.current
    end

    def staff_roles(user_id)
      Role.joins(:users).where(users: { id: user_id }, resource_type: "Company", resource_id: workspace_id,
        name: STAFF_ROLES)
    end
end
