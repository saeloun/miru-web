# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::BulkPreviousEmployments#update", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, current_workspace_id: company.id) }
  let(:target_user) { create(:user, current_workspace_id: company.id) }

  before do
    create(:employment, company:, user:)
    create(:employment, company:, user: target_user)
  end

  context "when user is an admin" do
    before do
      user.add_role :admin, company
      sign_in user
    end

    it "rolls history edits back on duplicate ID, then updates only the kept membership on retry" do
      current = target_user.employments.kept.find_by!(company:)
      historic = create(:employment, company:, user: target_user, employee_id: "reserved",
        discarded_at: Time.current, designation: "Historical")
      # Give history the lower primary key to catch an unscoped first-row lookup.
      current.update_columns(discarded_at: Time.current)
      historic.update_columns(discarded_at: nil)
      current, historic = historic, current
      payload = { employments: {
        current_employment: { employee_id: historic.employee_id, designation: "Updated" },
        added_employments: [{ company_name: "Past Company", role: "Developer" }]
      } }
      expect do
        patch api_v1_bulk_previous_employment_path(target_user), params: payload, headers: auth_headers(user)
      end.not_to change { target_user.previous_employments.count }
      expect(response).to have_http_status(422)
      expect(json_response["errors"]).to eq("Employee ID has already been taken")
      expect(json_response["error_details"]).to eq("model" => "Employment", "attribute" => "employee_id")
      payload[:employments][:current_employment][:employee_id] = "SI070"
      patch api_v1_bulk_previous_employment_path(target_user), params: payload, headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
      expect(current.reload.employee_id).to eq("SI070")
      expect(current.designation).to eq("Updated")
      expect(historic.reload.designation).to eq("SDE")
      expect(target_user.previous_employments.count).to eq(1)
    end

    it "identifies invalid historical fields without applying current or earlier history edits" do
      previous = create(:previous_employment, user: target_user)
      original_name = previous.company_name
      current = target_user.employments.kept.find_by!(company:)
      [[:company_name, "", "role"], [:role, "", "company_name"]].each do |attribute, value, other|
        patch api_v1_bulk_previous_employment_path(target_user), params: { employments: {
          current_employment: { designation: "Unsaved current" },
          added_employments: [{ company_name: "Unsaved history", role: "Developer" }],
          updated_employments: [{ id: previous.id, company_name: "Updated history", role: "Developer",
            attribute => value }]
        } }, headers: auth_headers(user)

        expect(response).to have_http_status(422)
        expect(json_response["error_details"]).to eq("model" => "PreviousEmployment", "attribute" => attribute.to_s)
        expect(json_response["errors"]).to include("can't be blank")
        expect(json_response["errors"]).not_to include(other.humanize)
        expect(previous.reload.company_name).to eq(original_name)
        expect(target_user.previous_employments.count).to eq(1)
        expect(current.reload.designation).to eq("SDE")
      end
    end

    it "identifies the real named employee ID constraint fallback" do
      current = target_user.employments.kept.find_by!(company:)
      create(:employment, company:, employee_id: "reserved")
      conflict = begin
        Employment.transaction(requires_new: true) { current.update_columns(employee_id: "reserved") }
      rescue ActiveRecord::RecordNotUnique => exception
        exception
      end
      allow_any_instance_of(Employment).to receive(:update_profile!).and_raise(conflict)

      patch api_v1_bulk_previous_employment_path(target_user), params: {
        employments: { current_employment: { employee_id: "reserved" } }
      }, headers: auth_headers(user)

      expect(response).to have_http_status(422)
      expect(json_response["errors"]).to eq("Employee ID has already been taken")
      expect(json_response["error_details"]).to eq("model" => "Employment", "attribute" => "employee_id")
    end

    it "updates employment details" do
      patch api_v1_bulk_previous_employment_path(target_user),
        params: {
          employments: {
            current_employment: {
              designation: "Senior Developer",
              employment_type: "full_time"
            },
            added_employments: [
              { company_name: "Acme Corp", role: "Developer" }
            ],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
    end

    it "uses the company day when validating the joining date from the employment editor" do
      company.update!(timezone: "Asia/Kolkata", date_format: "DD-MM-YYYY")
      current = target_user.employments.kept.find_by!(company:)
      current.update!(resigned_at: nil)

      Time.use_zone("UTC") do
        travel_to(Time.utc(2026, 12, 6, 18, 31)) do
          payload = { employments: { current_employment: { joined_at: "07-12-2026" } } }
          put api_v1_bulk_previous_employment_path(target_user), params: payload, headers: auth_headers(user)
          expect(response).to have_http_status(:ok)
          expect(current.reload.joined_at).to eq(Date.new(2026, 12, 7))

          payload[:employments][:current_employment][:joined_at] = "08-12-2026"
          put api_v1_bulk_previous_employment_path(target_user), params: payload, headers: auth_headers(user)
          expect(response).to have_http_status(422)
          expect(json_response["error_details"]).to eq("model" => "Employment", "attribute" => "joined_at")
          expect(current.reload.joined_at).to eq(Date.new(2026, 12, 7))
        end
      end
    end
  end

  context "when user is an employee updating own data" do
    before do
      user.add_role :employee, company
      sign_in user
    end

    it "can update own employment details" do
      patch api_v1_bulk_previous_employment_path(user),
        params: {
          employments: {
            current_employment: {},
            added_employments: [
              { company_name: "Previous Co", role: "Intern" }
            ],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)
      expect(response).to have_http_status(:ok)
    end

    it "cannot update a coworker's employment details" do
      patch api_v1_bulk_previous_employment_path(target_user),
        params: {
          employments: {
            current_employment: { designation: "Hacked" },
            added_employments: [],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)

      expect(response).to have_http_status(:forbidden)
    end
  end

  context "when the target user belongs to another company" do
    let(:other_company) { create(:company) }
    let(:other_user) { create(:user, current_workspace_id: other_company.id) }

    before do
      create(:employment, company: other_company, user: other_user)
      user.add_role :admin, company
      sign_in user
    end

    it "does not allow updating a user outside the current company" do
      patch api_v1_bulk_previous_employment_path(other_user),
        params: {
          employments: {
            current_employment: { designation: "Hacked" },
            added_employments: [],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)

      expect(response).to have_http_status(:not_found)
    end
  end

  context "when an employee tries to update another member" do
    before do
      user.add_role :employee, company
      sign_in user
    end

    it "is forbidden" do
      patch api_v1_bulk_previous_employment_path(target_user),
        params: {
          employments: {
            current_employment: {
              designation: "Hacked Title",
              employment_type: "full_time"
            },
            added_employments: [],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)
      expect(response).to have_http_status(:forbidden)
    end
  end

  context "when the target user belongs to another company" do
    let(:other_company) { create(:company) }
    let(:other_user) { create(:user, current_workspace_id: other_company.id) }

    before do
      create(:employment, company: other_company, user: other_user)
      user.add_role :admin, company
      sign_in user
    end

    it "returns not found" do
      patch api_v1_bulk_previous_employment_path(other_user),
        params: {
          employments: {
            current_employment: {},
            added_employments: [],
            updated_employments: [],
            removed_employment_ids: []
          }
        },
        headers: auth_headers(user)
      expect(response).to have_http_status(:not_found)
    end
  end

  context "when unauthenticated" do
    it "returns unauthorized" do
      patch api_v1_bulk_previous_employment_path(target_user),
        params: {
          employments: {
            current_employment: {},
            added_employments: [],
            updated_employments: [],
            removed_employment_ids: []
          }
        }
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
