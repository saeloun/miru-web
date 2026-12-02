# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::TimesheetEntry task_type persistence", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, current_workspace_id: company.id) }
  let(:client) { create(:client, company:) }
  let(:project) { create(:project, client:) }

  before do
    create(:employment, company:, user:)
    user.add_role :employee, company
    create(:project_member, user:, project:)
    sign_in user
  end

  it "persists non-default task_type on create and returns it in index and time_tracking endpoints" do
    work_date = Date.current

    send_request :post, api_v1_timesheet_entry_index_path, params: {
      project_id: project.id,
      timesheet_entry: {
        duration: 60,
        work_date: work_date.iso8601,
        note: "Architecture sync",
        bill_status: "non_billable",
        task_type: "meeting"
      }
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    created_id = json_response.dig("entry", "id")
    expect(json_response.dig("entry", "task_type")).to eq("meeting")
    expect(TimesheetEntry.find(created_id).task_type).to eq("meeting")

    send_request :get, api_v1_timesheet_entry_index_path, params: {
      from: work_date.beginning_of_month.iso8601,
      to: work_date.end_of_month.iso8601
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    index_entry = json_response.dig("entries", work_date.iso8601).find { |entry| entry["id"] == created_id }
    expect(index_entry["task_type"]).to eq("meeting")

    send_request :get, api_v1_time_tracking_index_path, params: {
      from: work_date.beginning_of_month.iso8601,
      to: work_date.end_of_month.iso8601
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    tracking_entry = json_response.dig("entries", work_date.iso8601).find { |entry| entry["id"] == created_id }
    expect(tracking_entry["task_type"]).to eq("meeting")
  end

  it "updates task_type on edit and defaults blank task_type to development" do
    entry = create(:timesheet_entry, user:, project:, work_date: Date.current, task_type: "research")

    send_request :put, api_v1_timesheet_entry_path(entry), params: {
      project_id: project.id,
      timesheet_entry: {
        duration: 90,
        work_date: entry.work_date.iso8601,
        note: "Debugging prod issue",
        bill_status: entry.bill_status,
        task_type: "debugging"
      }
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    expect(json_response.dig("entry", "task_type")).to eq("debugging")
    expect(entry.reload.task_type).to eq("debugging")

    send_request :put, api_v1_timesheet_entry_path(entry), params: {
      project_id: project.id,
      timesheet_entry: {
        duration: 90,
        work_date: entry.work_date.iso8601,
        note: "Back to default",
        bill_status: entry.bill_status,
        task_type: ""
      }
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:ok)
    expect(entry.reload.task_type).to eq("development")
  end

  it "rejects invalid task_type values" do
    send_request :post, api_v1_timesheet_entry_index_path, params: {
      project_id: project.id,
      timesheet_entry: {
        duration: 60,
        work_date: Date.current.iso8601,
        note: "Invalid type",
        bill_status: "non_billable",
        task_type: "invalid_type"
      }
    }, headers: auth_headers(user)

    expect(response).to have_http_status(:unprocessable_content)
  end
end
