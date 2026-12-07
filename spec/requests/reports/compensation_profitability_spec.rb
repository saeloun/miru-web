# frozen_string_literal: true

require "rails_helper"
require "csv"

RSpec.describe "Organization compensation profitability", type: :request do
  let(:company) { create(:company, plan_tier: "paid", compensation_proration: "calendar_days") }
  let(:admin) { create(:user, confirmed_at: Time.current, current_workspace: company) }
  let(:person) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil) }
  let!(:admin_employment) { create(:employment, company:, user: admin, joined_at: company.resolved_time_zone.today, resigned_at: nil) }
  let(:path) { "/reports/compensation-profitability" }

  before do
    admin.add_role(:admin, company)
    EmployeeRecord.create!(employment:, private_details: { "salary_amount" => "3100.00", "salary_currency" => "INR",
      "salary_frequency" => "monthly", "salary_effective_on" => "2026-01-01" })
    ProfitabilityProfile.create!(employment:, weekdays: [1, 2, 3, 4, 5], hours_per_day: 8)
    sign_in admin
  end

  def generate
    get "#{path}.json", params: { period: "month", anchor: "2026-07-01", currency: "INR" }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  it "renders the report, controls, expansion and private no-store headers" do
    get path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Annual Compensation", "Previous equivalent period", "Inspect #{person.full_name}", "Download CSV")
    expect(response.body).to include("Organization owners and admins only", "← Reports", company.name)
    expect(response.body).not_to include("Super Admins only", "/admin/compensation-profitability")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["X-Robots-Tag"]).to eq("noindex, nofollow")
  end

  it "links an uncertain salary warning to the scoped administrator review" do
    employment.compensation_versions.create!(effective_on: "2026-07-01", salary_details: employment.employee_record.private_details)
    get path, params: { period: "month", anchor: "2026-07-01", person_id: person.id }
    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    link = document.at_css("a[href^='/employee-records/#{employment.id}/salary-history']")
    expect(link&.text).to eq("Review salary history for employment #{employment.id}")
    expect(document.css(".quality").text).to include("Compensation history requires review")
  end

  it "links every unresolved employment after combining one person's report rows" do
    employment.compensation_versions.create!(effective_on: "2026-07-01", salary_details: employment.employee_record.private_details)
    latest = create(:employment, company:, user: person, joined_at: "2026-07-01", resigned_at: nil)

    get path, params: { period: "month", anchor: "2026-07-01", person_id: person.id }
    links = Nokogiri::HTML(response.body).css("a[href*='/salary-history']")
    expect(links.map { |link| link["href"].split("?").first }).to eq([salary_history_review_path(employment_id: employment.id)])

    latest.compensation_versions.create!(effective_on: "2026-07-01", salary_details: employment.employee_record.private_details)
    get path, params: { period: "month", anchor: "2026-07-01", person_id: person.id }
    links = Nokogiri::HTML(response.body).css("a[href*='/salary-history']")
    expect(links.map { |link| link["href"].split("?").first }).to contain_exactly(
      salary_history_review_path(employment_id: employment.id), salary_history_review_path(employment_id: latest.id))
  end

  context "when the company's date is ahead of UTC" do
    let(:company) { create(:india_company, plan_tier: "paid", compensation_proration: "calendar_days") }

    around do |example|
      Time.use_zone("UTC") do
        travel_to(Time.utc(2026, 12, 6, 18, 29)) { example.run }
      end
    end

    before { admin_employment.update!(joined_at: Date.new(2026, 12, 5)) }

    it "keeps report access when an admin saves the company joining date in the employment editor" do
      travel 2.minutes
      generate

      put api_v1_bulk_previous_employment_path(admin), params: {
        employments: { current_employment: { joined_at: "07-12-2026" } }
      }, headers: auth_headers(admin)
      expect(response).to have_http_status(:ok)
      expect(admin_employment.reload.joined_at).to eq(Date.new(2026, 12, 7))

      generate
    end

    it "allows access through the local resignation date and denies it the next local day" do
      admin_employment.update!(resigned_at: company.resolved_time_zone.today)
      generate

      travel 2.minutes
      get "#{path}.json"
      expect(response).to have_http_status(:forbidden)
    end
  end

  it "encrypts snapshots, audits generation and downloads the same snapshot after data changes" do
    payload = generate
    run = CompensationReportRun.last
    raw = CompensationReportRun.connection.select_value("SELECT payload FROM compensation_report_runs WHERE id = #{run.id}")
    expect(raw).not_to include(person.full_name, "3100")
    expect(run.audits.last.audited_changes.to_json).not_to include(person.full_name, "3100")
    expect(run.created_by).to eq(admin)
    EmployeeRecord.find_by!(employment:).update!(private_details: { "salary_amount" => "9999.00" })
    get payload.fetch("export_url")
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/csv")
    rows = CSV.parse(response.body)
    header_index = rows.index { |row| row.first == "Primary Project" }
    result = rows[header_index + 1]
    expect(result[15]).to eq("3100.0")
    expect(response.body).not_to include("9999")
    expect(run.audits.last.action).to eq("export")
  end

  it "shows readiness counts and preserves the generated counts in the CSV after source changes" do
    payload = generate
    expect(payload.fetch("data_quality")).to include("people" => 1, "complete_people" => 0, "flagged_people" => 1)
    employment.profitability_profile.destroy!
    get payload.fetch("export_url")
    rows = CSV.parse(response.body)
    expect(rows).to include(["Data readiness", "2026-07-01", "2026-07-31", "People", "1", "Complete people", "0", "Flagged people", "1"])
    expect(rows).to include(["Missing timesheets", "1"])
    expect(rows).not_to include(["Missing working schedule", "1"])
    get path, params: { period: "month", anchor: "2026-07-01", person_id: person.id }
    expect(response.body).to include("Data readiness", "0 of 1 person", "Missing working schedule", "Review reporting setup")
  end

  it "deduplicates person options and keeps the selector available when no rows match" do
    create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil)
    get path, params: { period: "month", anchor: "2026-07-01", person_id: person.id, department: "Absent" }
    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    expect(document.css("select#person_id option[value='#{person.id}']").size).to eq(1)
    expect(document.css("section[aria-label='Data readiness']").text).to include("No people match")
  end

  it "downloads pre-upgrade snapshots that do not have readiness metadata" do
    payload = generate
    run = CompensationReportRun.last
    old_payload = run.payload.deep_dup
    old_payload.delete("data_quality")
    old_payload.fetch("comparison").delete("data_quality")
    run.update!(payload: old_payload)
    get payload.fetch("export_url")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(person.full_name, "Compensation Cost")
    expect(response.body).not_to include("Data readiness")
  end

  it "rejects copied export links even for another authorized owner in the same organization" do
    admin_payload = generate
    person.add_role(:owner, company)
    sign_in person
    get admin_payload.fetch("export_url")
    expect(response).to have_http_status(:not_found)
    own_payload = generate
    get own_payload.fetch("export_url")
    expect(response).to have_http_status(:ok)
    sign_in admin
    get own_payload.fetch("export_url")
    expect(response).to have_http_status(:not_found)
  end

  %w[calendar_days working_days].each do |proration|
    it "identifies #{proration} in the screen and matching CSV" do
      company.update!(compensation_proration: proration)
      get path
      expect(response.body).to include("Payroll proration:", proration.humanize)
      payload = generate
      get payload.fetch("export_url")
      expect(CSV.parse(response.body)).to include(["Payroll proration", proration])
    end
  end

  %w[owner admin].each do |role|
    it "allows an active organization #{role} without platform Super Admin access" do
      person.add_role(role.to_sym, company)
      sign_in person
      expect(person).not_to be_super_admin
      payload = generate
      expect(payload.fetch("export_url")).to start_with("#{path}/exports/")
      get payload.fetch("export_url")
      expect(response).to have_http_status(:ok)
      post "#{path}/configure", params: { company_id: company.id, configuration: "policy", compensation_proration: "working_days" }
      expect(response).to redirect_to(path)
      expect(company.reload.compensation_proration).to eq("working_days")
    end
  end

  it "allows an organization owner created before an HR joining date is entered" do
    workspace = create(:company, plan_tier: "paid")
    CreateCompanyService.new(admin, company: workspace).process
    expect(workspace.employments.find_by!(user: admin).joined_at).to be_nil
    payload = generate
    get payload.fetch("export_url")
    expect(response).to have_http_status(:ok)
  end

  %w[manager employee book_keeper client].each do |role|
    it "blocks #{role} from the report, JSON, configuration and direct export downloads" do
      payload = generate
      person.add_role(role.to_sym, company)
      sign_in person
      get path
      expect(response).not_to have_http_status(:ok)
      get "#{path}.json"
      expect(response).to have_http_status(:forbidden)
      get payload.fetch("export_url")
      expect(response).not_to have_http_status(:ok)
      post "#{path}/configure", params: { company_id: company.id, configuration: "policy", compensation_proration: "working_days" }
      expect(response).not_to have_http_status(:see_other)
      expect(company.reload.compensation_proration).to eq("calendar_days")
      get "/admin/compensation-profitability.json"
      expect(response).to have_http_status(:forbidden)
    end
  end

  it "rejects revoked roles, inactive employment and free plans on existing exports" do
    payload = generate
    admin.remove_role(:admin, company)
    get payload.fetch("export_url")
    expect(response).not_to have_http_status(:ok)
    admin.add_role(:admin, company)
    today = company.resolved_time_zone.today
    admin_employment.update!(joined_at: today - 2, resigned_at: today.yesterday)
    get "#{path}.json"
    expect(response).to have_http_status(:forbidden)
    admin_employment.update_columns(resigned_at: nil, joined_at: today.tomorrow)
    get "#{path}.json"
    expect(response).to have_http_status(:forbidden)
    admin_employment.update!(joined_at: today, discarded_at: Time.current)
    get payload.fetch("export_url")
    expect(response).not_to have_http_status(:ok)
    admin_employment.undiscard!
    company.update!(plan_tier: "free", trial_started_at: nil)
    get payload.fetch("export_url")
    expect(response).not_to have_http_status(:ok)
  end

  it "grants no platform Super Admin bypass or cross-organization role access" do
    admin.update_column(:email, "hello@saeloun.com")
    admin.remove_role(:admin, company)
    admin.add_role(:owner, create(:company))
    expect(admin).to be_super_admin
    get "#{path}.json"
    expect(response).to have_http_status(:forbidden)
    expect(CompensationReportRun.count).to eq(0)
  end

  it "keeps legacy report and export URLs protected by the organization policy" do
    get "/admin/compensation-profitability.json"
    expect(response).to have_http_status(:ok)
    token = response.parsed_body.fetch("export_url").split("/").last
    get "/admin/compensation-profitability/exports/#{token}"
    expect(response).to have_http_status(:ok)
    admin.remove_role(:admin, company)
    get "/admin/compensation-profitability/exports/#{token}"
    expect(response).not_to have_http_status(:ok)
    post "/admin/compensation-profitability/configure", params: { company_id: company.id, configuration: "policy", compensation_proration: "working_days" }
    expect(response).not_to have_http_status(:see_other)
    expect(company.reload.compensation_proration).to eq("calendar_days")
  end

  it "requires authentication and rejects expired, modified and wrong-workspace links" do
    payload = generate
    url = payload.fetch("export_url")
    get "#{url}x"
    expect(response).to have_http_status(:not_found)
    travel 16.minutes do
      get url
      expect(response).to have_http_status(:not_found)
    end
    other_company = create(:company, plan_tier: "paid")
    admin.add_role(:owner, other_company)
    create(:employment, user: admin, company: other_company, resigned_at: nil)
    admin.update!(current_workspace: other_company)
    get url
    expect(response).to have_http_status(:not_found)
    sign_out admin
    get url
    expect(response).not_to have_http_status(:ok)
  end

  it "scopes configuration to the workspace, validates policies and audits compensation without salary amounts" do
    post "#{path}/configure", params: { company_id: company.id, configuration: "policy", compensation_proration: "unknown" }
    expect(response).to have_http_status(:unprocessable_entity)
    foreign = create(:employment)
    post "#{path}/configure", params: { company_id: company.id, configuration: "profile", employment_id: foreign.id,
      profitability_profile: { department: "Private" } }
    expect(response).to have_http_status(:not_found)
    post "#{path}/configure", params: { company_id: company.id, configuration: "compensation", employment_id: employment.id,
      salary_details: { salary_amount: "6200.00", salary_currency: "INR", salary_frequency: "monthly", salary_effective_on: "2026-07-16" } }
    expect(response).to have_http_status(:see_other)
    expect(employment.compensation_versions.count).to eq(2)
    audit = company.audits.last
    expect(audit.action).to eq("compensation_history")
    expect(audit.audited_changes.to_json).not_to include("6200")
  end

  context "with legacy salary without version history" do
    let(:future_salary) do
      { salary_amount: "6200.00", salary_currency: "INR", salary_frequency: "monthly", salary_effective_on: "2026-11-01" }
    end

    around { |example| travel_to(Time.utc(2026, 10, 15)) { example.run } }

    before { employment.compensation_versions.delete_all }

    def declare_future_salary(target = employment)
      post "#{path}/configure", params: { company_id: company.id, configuration: "compensation",
        employment_id: target.id, salary_details: future_salary }
    end

    it "preserves the original dated terms for review and audits both version IDs" do
      original = employment.employee_record.private_details
      expect(employment.employee_record.current_salary["salary_amount"]).to eq("3100.00")
      declare_future_salary
      expect(response).to have_http_status(:see_other)
      versions = employment.compensation_versions.reload.order(:id)
      expect(versions.count).to eq(2)
      expect(versions.first.salary_details).to eq(original)
      expect(versions.first.effective_on).to eq(Date.new(2026, 1, 1))
      expect(versions.first.reviewed_at).to be_nil
      expect(versions.last.reviewed_at).to be_present
      expect(CompensationVersion.history_requires_review?(employment)).to be(true)
      expect(employment.employee_record.reload.private_details).to eq(original)
      expect(company.audits.last.audited_changes).to include(compensation_version_id: versions.last.id,
        observed_compensation_version_id: versions.first.id)
      versions.first.update!(reviewed_at: Time.current)
      expect(employment.reload.employee_record.current_salary["salary_amount"]).to eq("3100.00")
    end

    it "observes undated terms on the company day without adding a salary start date" do
      company.update!(timezone: "Pacific Time (US & Canada)")
      original = employment.employee_record.private_details.except("salary_effective_on")
      employment.employee_record.update_columns(private_details: original)
      declare_future_salary
      observed = employment.compensation_versions.reload.order(:id).first
      expect(observed.salary_details).to eq(original)
      expect(observed.effective_on).to eq(Date.new(2026, 10, 14))
      expect(observed.reviewed_at).to be_nil
      expect(CompensationVersion.history_requires_review?(employment)).to be(true)
    end

    it "does not invent salary history for a contact-only record" do
      original = { "emergency_contact_name" => Faker::Name.name }
      employment.employee_record.update_columns(private_details: original)
      declare_future_salary
      expect(response).to have_http_status(:see_other)
      expect(employment.compensation_versions.reload.count).to eq(1)
      expect(CompensationVersion.history_requires_review?(employment)).to be(false)
      expect(employment.employee_record.reload.private_details).to eq(original)
    end

    it "does not revive an original salary that already has retired history" do
      original = employment.compensation_versions.create!(effective_on: "2026-01-01",
        salary_details: employment.employee_record.private_details, superseded_at: Time.current)
      declare_future_salary
      expect(response).to have_http_status(:see_other)
      expect(employment.compensation_versions.reload.count).to eq(2)
      expect(original.reload.superseded_at).to eq(Time.current)
      expect(employment.compensation_versions.active.count).to eq(1)
      expect(CompensationVersion.history_requires_review?(employment)).to be(false)
    end

    it "keeps a new employment without a private record free of invented history" do
      target = create(:employment, company:, resigned_at: nil)
      declare_future_salary(target)
      expect(response).to have_http_status(:see_other)
      expect(target.compensation_versions.count).to eq(1)
      expect(target.reload.employee_record).to be_nil
    end

    it "rolls back the observation and declaration if the audit fails" do
      original = employment.employee_record.private_details
      allow_any_instance_of(Company).to receive(:audits).and_raise("Synthetic audit failure")
      expect { declare_future_salary }.to raise_error("Synthetic audit failure")
      expect(employment.compensation_versions.reload).to be_empty
      expect(employment.employee_record.reload.private_details).to eq(original)
    end
  end

  it "rejects configuration from a stale organization tab before making changes" do
    other_company = create(:company, plan_tier: "paid", compensation_proration: "calendar_days")
    admin.add_role(:owner, other_company)
    create(:employment, company: other_company, user: admin, resigned_at: nil)
    admin.update!(current_workspace: other_company)
    post "#{path}/configure", params: { company_id: company.id, configuration: "policy", compensation_proration: "working_days" }
    expect(response).to have_http_status(:conflict)
    expect([company.reload.compensation_proration, other_company.reload.compensation_proration]).to eq(%w[calendar_days calendar_days])
    post "#{path}/configure", params: { configuration: "policy", compensation_proration: "working_days" }
    expect(response).to have_http_status(:conflict)
  end

  it "escapes spreadsheet formulas in names without changing numeric negative margins" do
    person.update_column(:first_name, "=1+1")
    payload = generate
    get payload.fetch("export_url")
    expect(response.body).to include("'=1+1")
    expect(response.body).to include("-3100.0")
  end

  it "keeps four-decimal billing rates visible on screen and in the CSV" do
    project = create(:project, client: create(:client, company:, currency: "INR"), billable: true)
    ProfitabilityBillingRate.create!(project:, user: person, effective_on: "2026-01-01", hourly_rate: "18.1234", currency: "INR")
    create(:timesheet_entry, project:, user: person, work_date: "2026-07-01", duration: 60, bill_status: "unbilled", review_status: "approved")
    get path, params: { period: "month", anchor: "2026-07-01" }
    expect(response.body).to include("INR 18.1234")
    expect(response.body).to include("INR 3,100.00")
    payload = generate
    get payload.fetch("export_url")
    expect(response.body).to include("18.1234")
  end

  it "labels future comparison periods as provisional in the HTML and CSV" do
    get path, params: { period: "month", anchor: 2.months.from_now.to_date.iso8601 }
    expect(response.body.scan("Provisional — period includes future dates").size).to eq(2)
    get "#{path}.json", params: { period: "month", anchor: 2.months.from_now.to_date.iso8601 }
    get response.parsed_body.fetch("export_url")
    expect(CSV.parse(response.body).select { |row| row.first == "Summary" }.last).to include("Provisional", "true")
  end
end
