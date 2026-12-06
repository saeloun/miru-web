# frozen_string_literal: true

require "rails_helper"
require "csv"

RSpec.describe "Employee reports and settings", type: :request do
  let(:company) { create(:company) }
  let(:admin) { create(:user, current_workspace: company) }
  let(:employee) { create(:user, current_workspace: company) }
  let!(:admin_employment) { create(:employment, company:, user: admin, resigned_at: nil) }
  let!(:employment) { create(:employment, company:, user: employee, resigned_at: nil) }
  let(:workspace_today) { company.resolved_time_zone.today }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_ENABLED").and_return("false")
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_SAELOUN_COMPANY_ID").and_return(nil)
    admin.add_role(:admin, company)
    employee.add_role(:employee, company)
    sign_in admin
  end

  def save_report(**attributes)
    post "/api/v1/employee_reports", params: {
      employee_report: { company_id: company.id, name: "Insurance", columns: %w[name family_members] }.merge(attributes)
    }, as: :json
  end

  it "lists source-defined metadata, saves only definitions, updates and deletes" do
    get "/api/v1/employee_reports"
    expect(response.parsed_body).to include("employee_reports" => [], "company_id" => company.id)
    expect(response.parsed_body.fetch("presets").fetch("insurance")).to include("family_members")
    expect(response.parsed_body.fetch("presets").fetch("salary")).to include("recorded_work_day_equivalents")
    expect(response.parsed_body.fetch("columns")).to include(a_hash_including("key" => "recorded_work_day_equivalents"))
    expect(response.parsed_body.fetch("columns").first.keys).to eq(%w[key label description])
    save_report
    expect(response).to have_http_status(:created)
    report = EmployeeReport.last
    expect(report.attributes.keys).to match_array(%w[id company_id name columns created_at updated_at])
    patch "/api/v1/employee_reports/#{report.id}", params: {
      employee_report: { company_id: company.id, name: "Salary", columns: ["salary_currency"] }
    }, as: :json
    expect(response.parsed_body.fetch("employee_report")).to include("name" => "Salary", "columns" => ["salary_currency"])
    delete "/api/v1/employee_reports/#{report.id}", params: { employee_report: { company_id: company.id } }, as: :json
    expect(response).to have_http_status(:no_content)
    expect(EmployeeReport.exists?(report.id)).to be(false)
  end

  [
    ["America/New_York", "2026-07-01T00:30:00Z", "2026-06"],
    ["Asia/Kolkata", "2026-06-30T20:00:00Z", "2026-07"],
    ["(GMT+05:30) Mumbai", "2026-06-30T20:00:00Z", "2026-07"]
  ].each do |timezone, instant, month|
    it "defaults to the company month for #{timezone} across the UTC month boundary" do
      company.update!(timezone:)
      Time.use_zone("UTC") do
        travel_to(Time.iso8601(instant)) do
          get "/api/v1/employee_reports"

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body).to include("company_id" => company.id, "current_month" => month)
        end
      end
    end
  end

  it "rejects stale company identity, unlisted/duplicate/malformed columns and empty names" do
    save_report(company_id: nil)
    expect(response).to have_http_status(:conflict)
    save_report(columns: ["password"])
    expect(response).to have_http_status(422)
    save_report(columns: %w[name name])
    expect(response).to have_http_status(422)
    save_report(columns: "name")
    expect(response).to have_http_status(:bad_request)
    save_report(name: "")
    expect(response).to have_http_status(422)
    expect(EmployeeReport.count).to eq(0)
  end

  it "downloads private formula-safe CSV of active staff, excluding other companies and clients" do
    employee.update_column(:first_name, "=SUM(A1)")
    EmployeeRecord.create!(employment:, private_details: { "bank_account_number" => "12345678" })
    other = create(:company)
    other_user = create(:user, current_workspace: other)
    create(:employment, company: other, user: other_user, resigned_at: nil)
    client = create(:user, current_workspace: company)
    create(:employment, company:, user: client, resigned_at: nil)
    client.add_role(:client, company)
    [{ joined_at: workspace_today.next_day }, { resigned_at: workspace_today.prev_day }, { discarded_at: Time.current }].each do |attributes|
      excluded = create(:user, current_workspace: company)
      excluded.add_role(:employee, company)
      create(:employment, company:, user: excluded, resigned_at: nil).update_columns(attributes)
    end
    discarded = create(:user, current_workspace: company, discarded_at: Time.current)
    discarded.add_role(:employee, company)
    create(:employment, company:, user: discarded, resigned_at: nil)
    save_report(columns: %w[name bank_account_number])
    get "/api/v1/employee_reports/#{EmployeeReport.last.id}/download", params: { month: "2026-10" }
    expect(response).to have_http_status(:ok)
    expect(CSV.parse(response.body).size).to eq(3)
    expect(response.body).to include("'=SUM(A1)", "12345678")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(response.headers["Content-Disposition"]).to include("attachment")
    expect(EmployeeReport.last.audits.last.audited_changes).to eq({})
    get "/api/v1/employee_reports/#{EmployeeReport.last.id}/download", params: { month: "2026-13" }
    expect(response).to have_http_status(:bad_request)
  end

  %w[workspace role actor_employment target_employment target_role report_removed].each do |change|
    it "withholds a private CSV after a #{change} change during generation" do
      record = create(:employee_record, :with_bank_details, employment:)
      account = record.reload.private_details.fetch("bank_account_number")
      report = EmployeeReport.create!(company:, name: "Synthetic private report", columns: ["bank_account_number"])
      other_company = create(:company) if change == "workspace"
      allow_any_instance_of(EmployeeReports::DownloadService).to receive(:process).and_wrap_original do |original, *arguments|
        csv = original.call(*arguments)
        expect(CSV.parse(csv, headers: true)["Bank account number"]).to include(account)
        case change
        when "workspace" then admin.update!(current_workspace: other_company)
        when "role" then admin.remove_role(:admin, company)
        when "actor_employment" then admin_employment.update_column(:resigned_at, workspace_today.prev_day)
        when "target_employment" then employment.update_column(:resigned_at, workspace_today.prev_day)
        when "target_role" then employee.remove_role(:employee, company)
        when "report_removed" then report.destroy!
        end
        csv
      end

      get "/api/v1/employee_reports/#{report.id}/download", params: { month: "2026-10" }

      expect(response).to have_http_status(change == "report_removed" ? :not_found : :forbidden)
      expect(response.media_type).to eq("application/json")
      expect(response.body).not_to include(account)
      expect(report.audits.where(action: "download")).to be_empty
    end
  end

  it "downloads with an unchanged CLI context but withholds the CSV after the selected workspace changes" do
    record = create(:employee_record, :with_bank_details, employment:)
    account = record.reload.private_details.fetch("bank_account_number")
    report = EmployeeReport.create!(company:, name: "Synthetic CLI report", columns: ["bank_account_number"])
    other_company = create(:company)
    session, token = CliSession.issue_for(user: admin, company:)
    sign_out admin

    get "/api/v1/employee_reports/#{report.id}/download", params: { month: "2026-10" }, headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:ok)
    expect(CSV.parse(response.body, headers: true)["Bank account number"]).to include(account)

    allow_any_instance_of(EmployeeReports::DownloadService).to receive(:process).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { admin.update!(current_workspace: other_company) }
    end

    get "/api/v1/employee_reports/#{report.id}/download", params: { month: "2026-10" }, headers: { "Authorization" => "Bearer #{token}" }

    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include(account)
    expect(admin.reload.current_workspace_id).to eq(other_company.id)
    expect(session.reload.revoked_at).to be_nil
    expect(report.audits.where(action: "download", user: admin).count).to eq(1)
    expect(CliSession.authenticate(token)&.company_id).to eq(company.id)
  end

  it "returns one workspace conflict before validating malformed columns on create and update" do
    report = EmployeeReport.create!(company:, name: "Original", columns: ["name"])
    [nil, company.id + 1].each do |company_id|
      ["name", [123]].each do |columns|
        [:post, :patch].each do |method|
          path = method == :post ? "/api/v1/employee_reports" : "/api/v1/employee_reports/#{report.id}"
          expect do
            public_send(method, path, params: { employee_report: { company_id:, columns:, name: "Changed" } }, as: :json)
          end.not_to change { EmployeeReport.pluck(:id, :name, :columns) }
          expect(response).to have_http_status(:conflict)
          expect(response.parsed_body.fetch("errors")).to include("workspace changed")
        end
      end
    end
  end

  it "scopes every saved-report action to the current company" do
    foreign = EmployeeReport.create!(company: create(:company), name: "Other", columns: ["name"])
    get "/api/v1/employee_reports/#{foreign.id}/download", params: { month: "2026-10" }
    expect(response).to have_http_status(:not_found)
    patch "/api/v1/employee_reports/#{foreign.id}", params: {
      employee_report: { company_id: company.id, name: "Changed" }
    }, as: :json
    expect(response).to have_http_status(:not_found)
    delete "/api/v1/employee_reports/#{foreign.id}", params: { employee_report: { company_id: company.id } }, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "defaults reminders off without inserting settings and accepts only an explicit boolean opt-in" do
    get "/api/v1/employee_record_settings"
    expect(response).to have_http_status(:ok), response.body
    expect(response.parsed_body).to eq("employee_record_setting" => {
      "company_id" => company.id, "occasion_reminders_enabled" => false })
    expect(EmployeeRecordSetting.count).to eq(0)
    patch "/api/v1/employee_record_settings", params: {
      employee_record_setting: { company_id: company.id, occasion_reminders_enabled: "true" }
    }, as: :json
    expect(response).to have_http_status(422)
    patch "/api/v1/employee_record_settings", params: {
      employee_record_setting: { company_id: company.id, occasion_reminders_enabled: true }
    }, as: :json
    expect(response.parsed_body.fetch("employee_record_setting")).to include("occasion_reminders_enabled" => true)
    patch "/api/v1/employee_record_settings", params: {
      employee_record_setting: { company_id: company.id + 1, occasion_reminders_enabled: false }
    }, as: :json
    expect(response).to have_http_status(:conflict)
    expect(EmployeeRecordSetting.last.occasion_reminders_enabled).to be(true)
  end

  it "exports insurance and salary presets for incomplete active profiles without inventing dates" do
    admin_employment.update_column(:joined_at, nil)
    employment.update_column(:joined_at, nil)
    record = EmployeeRecord.create!(employment:, private_details: { salary_amount: "123.45", salary_currency: "INR" })
    raw = EmployeeRecord.connection.select_value("SELECT private_details FROM employee_records WHERE id = #{record.id}")
    expect(raw).not_to include("123.45", "INR")
    expect(record.reload.private_details).to include("salary_amount" => "123.45", "salary_currency" => "INR")
    insured = create(:user, current_workspace: company, first_name: "Synthetic", last_name: "Insured",
      date_of_birth: Date.new(1990, 5, 6), phone: "+14155550123")
    insured.add_role(:employee, company)
    insured_employment = create(:employment, company:, user: insured, joined_at: Date.new(2020, 3, 2),
      resigned_at: nil, employee_id: "INS-2461", designation: "Engineer")
    family = [
      { "name" => "Synthetic Spouse", "date_of_birth" => "1991-07-08", "gender" => "Female", "relationship" => "Spouse" },
      { "name" => "Synthetic Child", "date_of_birth" => "2018-09-10", "gender" => "Male", "relationship" => "Child" }
    ]
    insured_record = create(:employee_record, employment: insured_employment, private_details: { family_members: family })
    family_ciphertext = EmployeeRecord.connection.select_value(EmployeeRecord.sanitize_sql_array(
      ["SELECT private_details FROM employee_records WHERE id = ?", insured_record.id]))
    expect(JSON.parse(family_ciphertext)).to include(
      "p" => a_string_matching(/\S/),
      "h" => a_hash_including("iv" => a_string_matching(/\S/), "at" => a_string_matching(/\S/)))
    expect(family_ciphertext).not_to include(*family.flat_map { |member| member.values_at("name", "date_of_birth") })
    expect(insured_record.reload.private_details.fetch("family_members")).to eq(family)
    %w[insurance salary].each do |preset|
      save_report(name: preset, columns: EmployeeReports::Columns::PRESETS.fetch(preset.to_sym))
      expect(response).to have_http_status(:created)
      get "/api/v1/employee_reports/#{EmployeeReport.last.id}/download", params: { month: "2026-10" }
      expect(response).to have_http_status(:ok)
      rows = CSV.parse(response.body, headers: true)
      expect(rows.size).to eq(3)
      incomplete_rows = rows.reject { |row| row["Employee ID"] == "INS-2461" }
      expect(incomplete_rows.size).to eq(2)
      incomplete_rows.each do |row|
        expect(row["Joining date"]).to eq("") if preset == "insurance"
        expect(row["Month calendar weekdays (Mon–Fri)"]).to eq("") if preset == "salary"
      end
      if preset == "insurance"
        insured_row = rows.find { |row| row["Employee ID"] == "INS-2461" }
        expect(insured_row.to_h.except("Family members (JSON)")).to eq(
          "Employee name" => "Synthetic Insured", "Date of birth" => "1990-05-06", "Joining date" => "2020-03-02",
          "Employee ID" => "INS-2461", "Designation" => "Engineer", "Phone" => "'+14155550123")
        expect(JSON.parse(insured_row["Family members (JSON)"])).to eq(family)
      end
      expect(response.body).to include("123.45") if preset == "salary"
    end
  end

  it "denies staff, inactive admins and cross-company roles" do
    sign_in employee
    get "/api/v1/employee_reports"
    expect(response).to have_http_status(:forbidden)
    get "/api/v1/employee_record_settings"
    expect(response).to have_http_status(:forbidden)
    sign_in admin
    admin.remove_role(:admin, company)
    admin.add_role(:admin, create(:company))
    get "/api/v1/employee_reports"
    expect(response).to have_http_status(:forbidden)
    admin.add_role(:admin, company)
    admin_employment.update_column(:resigned_at, workspace_today.prev_day)
    get "/api/v1/employee_reports"
    expect(response).to have_http_status(:forbidden)
  end

  it "requires CSRF for cookie-authenticated report and reminder mutations" do
    controllers = [Api::V1::EmployeeReportsController, Api::V1::EmployeeRecordSettingsController]
    originals = controllers.map(&:allow_forgery_protection)
    controllers.each { |controller| controller.allow_forgery_protection = true }
    save_report
    expect(response).to have_http_status(422)
    sign_in admin
    patch "/api/v1/employee_record_settings", params: {
      employee_record_setting: { company_id: company.id, occasion_reminders_enabled: true }
    }, as: :json
    expect(response).to have_http_status(422)
    expect(EmployeeReport.count).to eq(0)
    expect(EmployeeRecordSetting.count).to eq(0)
  ensure
    controllers.zip(originals).each { |controller, original| controller.allow_forgery_protection = original }
  end
end
