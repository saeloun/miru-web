# frozen_string_literal: true

module AuthResponsePayload
  private

    def safe_user_payload(user)
      user.as_json(only: [:id, :email, :first_name, :last_name, :current_workspace_id, :locale])
    end

    def cli_signed_in_payload(user, company:)
      cli_session, plain_token = CliSession.issue_for(user:, company:)

      {
        notice: I18n.t("devise.sessions.signed_in"),
        user: safe_user_payload(user),
        company: { id: company.id, name: company.name },
        cli_session: { token: plain_token, expires_at: cli_session.expires_at.iso8601 }
      }
    end

    def auth_user_payload(user, include_token: false, include_avatar: false, include_confirmed: false)
      payload = safe_user_payload(user)
      payload[:token] = user.token if include_token
      payload[:avatar_url] = user.avatar_url if include_avatar
      payload[:confirmed] = user.confirmed? if include_confirmed
      payload[:is_super_admin] = user.super_admin?
      payload
    end

    def company_role_payload(user, company)
      user.roles.find_by(resource: company)&.name
    end

    def company_payload(company, user:)
      return nil unless company

      company.attributes.slice(
        "id",
        "name",
        "base_currency",
        "fiscal_year_end",
        "date_format",
        "business_phone",
        "tax_id",
        "ein",
        "us_taxpayer_id",
        "plan_tier"
      ).merge(
        "payroll_review_enabled" => Payroll::Entitlement.enabled?(company.id),
        "employee_records_available" => company.id == user.current_workspace_id &&
          EmployeeRecordPolicy.new(user, EmployeeRecord).index?,
        "address" => company.current_address,
        "logo" => company.company_logo,
        "pro_access" => company.pro_access?,
        "current_plan_label" => company.current_plan_label,
        "billing_exempt" => company.billing_exempt?,
        "trial_active" => company.trial_active?,
        "trial_ends_at" => company.trial_ends_at,
        "trial_expired" => company.trial_expired?,
        "subscription_status" => company.current_subscription_status,
        "team_member_limit" => company.team_member_limit,
        "used_team_seats" => company.used_team_seats,
        "reserved_team_seats" => company.reserved_team_seats,
        "team_member_limit_reached" => company.team_member_limit_reached?
      )
    end

    def signed_in_payload(user, company:, notice:, include_token: false)
      {
        notice:,
        user: auth_user_payload(user, include_token:),
        company_role: company_role_payload(user, company),
        company: company_payload(company, user:)
      }
    end

    def desktop_signed_in_payload(user, company:, google_oauth_success:)
      {
        user: auth_user_payload(user, include_token: true),
        avatar_url: user.avatar_url,
        company_role: company_role_payload(user, company),
        confirmed_user: user.confirmed?,
        company: company_payload(company, user:),
        google_oauth_success:
      }
    end

    def mobile_signed_in_payload(user, company:)
      {
        user: auth_user_payload(user, include_token: true, include_avatar: true, include_confirmed: true),
        company_role: company_role_payload(user, company),
        company: company_payload(company, user:)
      }
    end

    def authenticated_user_payload(user, company:)
      {
        user: auth_user_payload(user, include_token: true, include_avatar: true, include_confirmed: true),
        company_role: company_role_payload(user, company),
        company: company_payload(company, user:)
      }
    end
end
