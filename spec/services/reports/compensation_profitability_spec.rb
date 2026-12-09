# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::CompensationProfitability do
  let(:company) { create(:company, plan_tier: "paid", base_currency: "INR", fiscal_year_end: "March", compensation_proration: "calendar_days") }
  let(:admin) do
    create(:user, confirmed_at: Time.current, current_workspace: company).tap do |user|
      user.add_role(:admin, company)
      create(:employment, company:, user:, joined_at: company.resolved_time_zone.today, resigned_at: nil)
    end
  end
  let(:person) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil) }
  let!(:profile) { ProfitabilityProfile.create!(employment:, weekdays: [1, 2, 3, 4, 5], hours_per_day: 8) }
  let!(:record) do
    EmployeeRecord.create!(employment:, private_details: { "salary_amount" => "3100.00", "salary_currency" => "INR",
      "salary_frequency" => "monthly", "salary_effective_on" => "2026-01-01" })
  end
  let(:client) { create(:client, company:, currency: "USD") }
  let(:project) { create(:project, client:, billable: true) }
  let(:filters) { { period: "custom", from: "2026-07-01", to: "2026-07-31", currency: "INR" } }

  before { ExchangeRate.set_rate("USD", "INR", 80, Date.new(2026, 1, 1), "synthetic") }

  def report(**overrides)
    described_class.new(user: admin, company:, filters: filters.merge(overrides)).process
  end

  def row(**overrides)
    report(**overrides).fetch(:people).find { |item| item[:person_id] == person.id }
  end

  def entry(date: "2026-07-01", duration: 480, review_status: "approved", bill_status: "unbilled", project_record: project)
    create(:timesheet_entry, user: person, project: project_record, work_date: date, duration:, review_status:, bill_status:)
  end

  def rate(amount: 100, effective_on: "2026-01-01", project_record: project, currency: "USD", billing_method: "hourly")
    ProfitabilityBillingRate.create!(project: project_record, user: person, hourly_rate: amount, currency:, effective_on:, billing_method:)
  end


  it "restores old-path legacy salary costs only after observing and reviewing the missing terms" do
    travel_to Time.utc(2026, 7, 31, 12) do
      employment.compensation_versions.delete_all
      employment.compensation_versions.create!(effective_on: "2026-12-01",
        salary_details: record.private_details.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-12-01"),
        reviewed_at: Time.current)
      expect(row[:flags]).to include("compensation_history_requires_review")
      expect(row[:compensation_cost]).to be_nil
      observed = record.observe_legacy_salary!
      expect(observed.reviewed_at).to be_nil
      observed.update!(reviewed_at: Time.current)
      expect(row[:compensation_cost]).to eq(3100.to_d)
      expect(record.reload.current_salary["salary_amount"]).to eq("3100.00")
    end
  end

  it "includes people with costs and no projects, retains negative margins and uses N/A for zero-revenue percentages" do
    result = row
    expect(result).to include(compensation_cost: 3100.to_d, salary_inr: 3100.to_d, salary_usd: 38.75.to_d,
      revenue: 0.to_d, margin: -3100.to_d, margin_percentage: nil, days_to_yearly_salary: nil,
      annual_compensation: 37_200.to_d, available_hours: 184.to_d)
    expect(result[:flags]).to include("missing_timesheets")
  end

  it "uses dated project rates, all projects, approved billable time and same-currency amounts" do
    rate
    rate(amount: 200, effective_on: "2026-07-16")
    entry
    entry(date: "2026-07-16")
    entry(date: "2026-07-02", bill_status: "non_billable")
    entry(review_status: "pending_review")
    entry(review_status: "not_required")
    other = create(:project, client:, billable: true)
    rate(amount: 8000, project_record: other, currency: "INR")
    entry(project_record: other)
    profile.update!(primary_project: other)
    result = row
    expect(result).to include(total_hours: 32.to_d, billable_hours: 24.to_d, revenue: 256_000.to_d,
      primary_project_id: other.id, margin: 252_900.to_d)
    expect(result[:effective_rate]).to be_within(0.001).of(256_000.to_d / 24)
    expect(result[:flags]).to include("unapproved_hours_excluded")
    expect(result[:projects].size).to eq(2)
    expect(report[:exchange_rates]).to include(hash_including(from: "USD", to: "INR", date: "2026-01-01", source: "synthetic", rate: 80.to_d))
    expect(row(primary_project_id: other.id)[:revenue]).to eq(256_000.to_d)
    expect(row(client_id: client.id)[:revenue]).to eq(256_000.to_d)
  end

  it "summarizes data-quality flags per person after filters, including an empty result" do
    create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil)
    result = report(person_id: person.id)
    expect(result[:data_quality]).to include(people: 1, complete_people: 0, flagged_people: 1)
    expect(result[:data_quality][:flags]).to include("missing_timesheets" => 1, "multiple_employment_records_require_review" => 1)
    expect(result[:comparison][:data_quality][:flags]).to include("missing_timesheets" => 1)
    expect(report(person_id: person.id, department: "Absent")[:data_quality]).to eq(
      people: 0, complete_people: 0, flagged_people: 0, flags: {})
  end

  it "marks complete approved records as ready without concealing incomplete comparison data" do
    rate
    entry
    result = report
    expect(result[:data_quality]).to eq(people: 1, complete_people: 1, flagged_people: 0, flags: {})
    expect(result[:comparison][:data_quality][:flagged_people]).to eq(1)
  end

  it "keeps a deduplicated period-specific person selector when filters narrow the report" do
    create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil)
    client_user = create(:user, current_workspace: company)
    client_user.add_role(:client, company)
    create(:employment, company:, user: client_user, joined_at: "2026-01-01", resigned_at: nil)
    result = report(person_id: person.id, department: "Absent")
    expect(result[:people]).to be_empty
    expect(result[:available_people]).to eq([{ id: person.id, name: person.full_name }])
  end

  it "excludes client-only people after their only compensation history is superseded" do
    client_user = create(:user, current_workspace: company)
    client_user.add_role(:client, company)
    client_employment = create(:employment, company:, user: client_user, joined_at: "2026-01-01", resigned_at: nil)
    version = client_employment.compensation_versions.create!(effective_on: "2026-01-01", salary_details: record.private_details)
    expect(report[:available_people]).to include(hash_including(id: client_user.id))

    version.update!(superseded_at: Time.current)

    result = report
    expect(result[:people]).not_to include(hash_including(person_id: client_user.id))
    expect(result[:available_people]).not_to include(hash_including(id: client_user.id))
  end

  it "matches filters against every employment while preserving the person's reconciliation warning" do
    profile.update!(department: "Engineering", primary_project: project)
    employment.update!(resigned_at: "2026-07-15")
    create(:employment, company:, user: person, joined_at: "2026-07-16", resigned_at: nil)

    [{ department: "Engineering" }, { primary_project_id: project.id }, { status: "exited" }].each do |filter|
      result = report(**filter)
      expect(result[:people].size).to eq(1)
      expect(result[:people].first).to include(person_id: person.id, compensation_cost: nil, revenue: nil)
      expect(result[:data_quality][:flags]).to include("multiple_employment_records_require_review" => 1)
    end
  end

  it "converts each day's cost at its applicable FX rate instead of converting the whole period at its final rate" do
    ExchangeRate.set_rate("USD", "INR", 40, Date.new(2026, 7, 16), "synthetic later rate")
    result = row(currency: "USD")
    expect(result[:salary_inr]).to eq(3100.to_d)
    expect(result[:salary_usd]).to be_within(0.000001).of(58.75.to_d)
    expect(result[:compensation_cost]).to eq(result[:salary_usd])
  end

  it "reconciles a compensation currency change during a month in both reporting currencies" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "62.00", "salary_currency" => "USD",
      "salary_effective_on" => "2026-07-16"))
    result = row
    expect(result).to include(annual_compensation: 744.to_d, compensation_currency: "USD", compensation_cost: 4060.to_d,
      salary_inr: 4060.to_d, salary_usd: 50.75.to_d)
    expect(row(currency: "USD")[:compensation_cost]).to eq(50.75.to_d)
  end

  it "uses leap-day proration and compares a single day with the immediately preceding day" do
    employment.update!(joined_at: "2024-01-01")
    record.update!(private_details: record.private_details.merge("salary_amount" => "2900.00", "salary_effective_on" => "2024-01-01"))
    result = report(from: "2024-02-29", to: "2024-02-29")
    expect(result[:people].first).to include(compensation_cost: 100.to_d, available_hours: 8.to_d)
    expect(result[:comparison]).to include(from: "2024-02-28", to: "2024-02-28")
    expect(result[:comparison][:people].first[:compensation_cost]).to eq(100.to_d)
  end

  it "keeps utilization above 100 percent for approved overtime and excludes rejected hours" do
    rate
    entry(duration: 720)
    entry(duration: 60, review_status: "rejected")
    expect(row(from: "2026-07-01", to: "2026-07-01")).to include(total_hours: 12.to_d, billable_hours: 12.to_d,
      available_hours: 8.to_d, utilization: 150.to_d, revenue: 96_000.to_d)
  end

  it "accepts 366 inclusive days and rejects 367 days at the custom-range boundary" do
    expect(report(from: "2026-01-01", to: "2027-01-01")[:to]).to eq("2027-01-01")
    expect { report(from: "2026-01-01", to: "2027-01-02") }.to raise_error(described_class::InvalidFilters)
  end

  it "preserves salary changes and prorates each dated amount, joining and exit inclusively" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-07-16"))
    expect(employment.compensation_versions.count).to eq(2)
    expect(row).to include(compensation_cost: 4700.to_d, annual_compensation: 74_400.to_d)
    employment.update!(joined_at: "2026-07-10", resigned_at: "2026-07-20")
    expect(row[:compensation_cost]).to eq(1600.to_d)
    expect(row[:compensation_changes].size).to eq(2)
  end

  it "uses annual compensation without multiplying it by twelve" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "37200.00", "salary_frequency" => "annual"))
    expect(row).to include(annual_compensation: 37_200.to_d, compensation_cost: 3100.to_d)
    record.update!(private_details: record.private_details.merge("salary_amount" => "100000.00"))
    expect(row[:annual_compensation]).to eq(100_000.to_d)
  end

  it "keeps one row per person and flags repeated employment records rather than double-counting" do
    create(:employment, company:, user: person, joined_at: "2026-01-01", resigned_at: nil)
    result = report
    expect(result[:people].size).to eq(1)
    expect(result[:people].first[:flags]).to include("multiple_employment_records_require_review")
    expect(result[:summary][:gross_compensation_burn]).to be_nil
    expect(result[:summary][:overall_utilization]).to be_nil
  end

  it "preserves manually corrected history when the mutable current salary is edited later" do
    employment.compensation_versions.create!(effective_on: "2026-01-01",
      salary_details: record.private_details.merge("salary_amount" => "6200.00"), reviewed_at: Time.current)
    record.update!(private_details: record.private_details.merge("salary_amount" => "9300.00", "salary_effective_on" => "2026-10-01"))
    expect(row[:compensation_cost]).to eq(6200.to_d)
  end

  it "withholds salary and financial costs until unknown legacy history is reviewed" do
    legacy = employment.compensation_versions.create!(effective_on: "2026-07-01",
      salary_details: record.private_details.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-07-01"))
    result = row
    expect(result).to include(compensation_cost: nil, salary_inr: nil, salary_usd: nil, annual_compensation: nil, margin: nil)
    expect(result[:flags]).to include("compensation_history_requires_review")
    expect(record.current_salary.values).to all(be_nil)
    legacy.update!(reviewed_at: Time.current)
    employment.compensation_versions.reset
    expect(row[:compensation_cost]).to eq(6200.to_d)
    expect(record.current_salary["salary_amount"]).to eq("6200.00")
  end

  it "excludes a canceled pending salary from historical compensation costs" do
    original = record.private_details.dup
    travel_to(Time.utc(2026, 7, 1, 12)) do
      record.update!(private_details: original.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-07-16"))
      record.update!(private_details: original)
    end

    expect(row[:compensation_cost]).to eq(3100.to_d)
  end

  it "does not invent a salary effective date when the private record is incomplete" do
    record.update!(private_details: record.private_details.merge("salary_effective_on" => nil))
    result = row(period: "month", anchor: Date.current.iso8601)
    expect(result[:compensation_cost]).to be_nil
    expect(result[:flags]).to include("missing_compensation")
  end

  it "uses a newly dated salary after an undated salary is corrected retroactively" do
    record.update!(private_details: record.private_details.merge("salary_effective_on" => nil))
    expect do
      record.update!(private_details: record.private_details.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-07-01"))
    end.to change { employment.compensation_versions.count }.by(1)
    expect(row(period: "month", anchor: Date.current.iso8601)[:compensation_cost]).to eq(6200.to_d)
    expect(row[:compensation_cost]).to eq(6200.to_d)
  end

  it "resolves the same complete backdated correction for salary display and compensation costs" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "9300.00",
      "salary_frequency" => nil, "salary_effective_on" => "2026-07-16"))
    correction = record.private_details.merge("salary_amount" => "6200.00", "salary_frequency" => "monthly", "salary_effective_on" => "2026-07-01")
    employment.compensation_versions.create!(effective_on: "2026-07-01", salary_details: correction, reviewed_at: Time.current)

    expect(row[:compensation_cost]).to eq(6200.to_d)
    expect(record.current_salary).to eq(correction)
  end

  it "keeps incomplete latest terms visible and flags missing compensation without a later correction" do
    configured = record.private_details.merge("salary_frequency" => nil, "salary_effective_on" => "2026-07-01")
    record.update!(private_details: configured)

    expect(record.current_salary).to eq(configured)
    expect(row[:compensation_cost]).to be_nil
    expect(row[:flags]).to include("missing_compensation")
  end

  it "does not infer a historical salary start from an observed legacy undated salary" do
    travel_to(Time.utc(2026, 7, 1, 12)) do
      record.update!(private_details: record.private_details.merge("salary_effective_on" => nil))
      employment.compensation_versions.delete_all
      record.update!(private_details: record.private_details.merge("salary_amount" => "6200.00", "salary_effective_on" => "2026-07-16"))

      result = row(period: "custom", from: "2026-07-01", to: "2026-07-15")
      expect(result[:compensation_cost]).to be_nil
      expect(result[:flags]).to include("missing_compensation")
    end
  end

  it "retains employee salary before a transition into dated consultant compensation" do
    enable_synthetic_payroll(company.id)
    employment.consultant_compensations.create!(effective_on: "2026-08-01", monthly_fee: "6200.00", hours_per_day: "8.00",
      weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: "Synthetic", change_reason: "Synthetic transition", created_by: admin)
    expect(row[:compensation_cost]).to eq(3100.to_d)
    expect(row(period: "month", anchor: "2026-08-01")[:compensation_cost]).to eq(6200.to_d)
  end

  it "keeps cost-only people visible when filtering their designated primary project's client" do
    profile.update!(primary_project: project)
    expect(row(client_id: client.id)).to include(revenue: 0.to_d, compensation_cost: 3100.to_d)
  end

  it "captures project rate and currency edits from their recording date without auditing the amount" do
    member = create(:project_member, project:, user: person, hourly_rate: 10)
    member.update!(hourly_rate: 20)
    client.update!(currency: "INR")
    rates = ProfitabilityBillingRate.where(project:, user: person).order(:id)
    expect(rates.pluck(:hourly_rate, :currency)).to eq([[10.to_d, "USD"], [20.to_d, "USD"], [20.to_d, "INR"]])
    expect(rates.pluck(:effective_on).uniq).to eq([Date.current])
    expect(rates.last.audits.last.audited_changes).not_to have_key("hourly_rate")
    expect(row[:revenue]).to eq(0.to_d)
  end

  it "captures an intentional zero-rate edit while leaving unconfigured default rates unavailable" do
    member = create(:project_member, project:, user: person, hourly_rate: 100)
    member.update!(hourly_rate: 0)
    expect(ProfitabilityBillingRate.where(project:, user: person).order(:id).last.hourly_rate).to eq(0)
    entry(date: Date.current)
    result = row(period: "month", anchor: Date.current.iso8601)
    expect(result[:revenue]).to eq(0)
    expect(result[:flags]).not_to include("missing_effective_billing_rate")
    other = create(:project, client:, billable: true)
    create(:project_member, project: other, user: person, hourly_rate: 0)
    expect(ProfitabilityBillingRate.where(project: other, user: person)).to be_empty
  end

  it "flags missing compensation, missing FX, missing rates, schedule and payroll policy instead of zero" do
    entry
    result = row
    expect(result[:revenue]).to be_nil
    expect(result[:flags]).to include("missing_effective_billing_rate")
    record.update!(private_details: record.private_details.merge("salary_effective_on" => "2026-08-01"))
    # The earlier dated salary still applies until the new version takes effect.
    expect(row[:compensation_cost]).to eq(3100.to_d)
    employment.compensation_versions.delete_all
    expect(row[:compensation_cost]).to be_nil
    expect(row[:flags]).to include("missing_compensation")
    profile.destroy!
    company.update!(compensation_proration: nil)
    ExchangeRate.delete_all
    result = row
    expect(result[:available_hours]).to be_nil
    expect(result[:flags]).to include("missing_working_schedule", "missing_payroll_proration_policy")
  end

  it "does not use future exchange rates or lose a known native cost when a conversion is missing" do
    ExchangeRate.delete_all
    ExchangeRate.set_rate("USD", "INR", 90, Date.new(2026, 8, 1), "future")
    expect(row).to include(salary_inr: 3100.to_d, salary_usd: nil, compensation_cost: 3100.to_d)
    expect(row[:flags]).to include("missing_exchange_rate_INR_USD")
  end

  it "flags fixed-fee revenue and margin as unavailable without an allocation method" do
    rate(amount: nil, billing_method: "fixed_fee")
    entry
    expect(row).to include(revenue: nil, margin: nil, margin_percentage: nil)
    expect(row[:flags]).to include("fixed_fee_allocation_unavailable")
    expect(report[:summary][:overall_margin]).to be_nil
  end

  it "derives margin and utilization from aggregate values" do
    rate
    entry
    other = create(:user, current_workspace: company)
    other_employment = create(:employment, company:, user: other, joined_at: "2026-07-01", resigned_at: nil)
    ProfitabilityProfile.create!(employment: other_employment, weekdays: [1, 2, 3, 4, 5], hours_per_day: 4)
    EmployeeRecord.create!(employment: other_employment, private_details: record.private_details)
    result = report
    expect(result[:summary][:overall_utilization]).to be_within(0.001).of(8.to_d / 276 * 100)
    expect(result[:summary][:overall_margin_percentage]).to be_within(0.001).of((64_000.to_d - 6200) / 64_000 * 100)
    expect(result[:summary][:net_compensation_burn]).to eq(-57_800.to_d)
  end

  it "uses working-day proration only with the configured policy" do
    company.update!(compensation_proration: "working_days")
    expect(row(from: "2026-07-01", to: "2026-07-01")[:compensation_cost]).to eq("134.78".to_d)
    expect(row[:compensation_cost]).to eq(3100.to_d)
  end

  it "returns exact currency totals for a full month with repeating daily compensation" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "6200.00"))

    expect(row(from: "2026-11-01", to: "2026-11-30"))
      .to include(compensation_cost: 6200.to_d, salary_inr: 6200.to_d, salary_usd: "77.50".to_d)
  end

  it "rounds the period total after accumulating daily compensation" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "100.00"))

    expect(row(from: "2026-11-01", to: "2026-11-02"))
      .to include(compensation_cost: "6.67".to_d, salary_inr: "6.67".to_d, salary_usd: "0.08".to_d)
  end

  it "rounds a converted half-cent upward in the report and salary currency totals" do
    record.update!(private_details: record.private_details.merge("salary_amount" => "2412.00"))

    expect(row(from: "2026-11-01", to: "2026-11-01", currency: "USD"))
      .to include(compensation_cost: "1.01".to_d, salary_usd: "1.01".to_d, salary_inr: "80.40".to_d)
  end

  %w[calendar_days working_days].each do |proration|
    it "keeps paid holidays and counts duplicate holiday sources once under #{proration}" do
      company.update!(compensation_proration: proration)
      holiday = create(:holiday, company:, year: 2026, holiday_types: ["national"])
      info = create(:holiday_info, holiday:, category: :national, date: "2026-07-01")
      create(:timeoff_entry, user: person, leave_type: nil, holiday_info: info, leave_date: info.date)
      expect(row[:available_hours]).to eq(176.to_d)
      expect(row[:compensation_cost]).to be_within(0.0001).of(3100.to_d)
    end

    it "handles a weekend-only period without dividing by zero under #{proration}" do
      company.update!(compensation_proration: proration)
      cost = proration == "calendar_days" ? 100.to_d : 0.to_d
      expect(row(from: "2026-07-04", to: "2026-07-04")).to include(compensation_cost: cost, available_hours: 0.to_d,
        utilization: nil, days_to_yearly_salary: nil, margin: -cost, margin_percentage: nil)
    end
  end

  it "flags recorded leave without an approval state and withholds finalized utilization" do
    leave = create(:leave, company:)
    leave_type = create(:leave_type, leave:)
    create(:timeoff_entry, user: person, leave_type:, leave_date: "2026-07-01", duration: 240)
    expect(row).to include(available_hours: nil, utilization: nil)
    expect(row[:flags]).to include("leave_approval_unavailable")
  end

  it "supports fiscal, quarter and leap-year comparisons and validates reporting ranges" do
    result = report(period: "financial_year", anchor: "2026-07-01")
    expect(result).to include(from: "2026-04-01", to: "2027-03-31")
    expect(result[:comparison]).to include(from: "2025-04-01", to: "2026-03-31")
    expect(report(period: "quarter", anchor: "2026-07-01")[:comparison]).to include(from: "2026-04-01", to: "2026-06-30")
    expect(report(period: "month", anchor: "2024-03-01")[:comparison]).to include(from: "2024-02-01", to: "2024-02-29")
    expect { report(from: "2026-07-31", to: "2026-07-01") }.to raise_error(described_class::InvalidFilters)
    expect { report(currency: "EUR") }.to raise_error(described_class::InvalidFilters)
    expect { report(from: "bad") }.to raise_error(described_class::InvalidFilters)
  end

  it "keeps February financial years aligned across leap years and rejects missing configuration" do
    company.fiscal_year_end = "February"
    expect(report(period: "financial_year", anchor: "2027-03-01")).to include(from: "2027-03-01", to: "2028-02-29")
    expect(report(period: "financial_year", anchor: "2028-03-01")).to include(from: "2028-03-01", to: "2029-02-28")
    company.fiscal_year_end = nil
    expect { report(period: "financial_year") }.to raise_error(described_class::InvalidFilters, "Configure the financial year end month")
  end

  it "denies the underlying query before loading data for unauthorized roles and other workspaces" do
    expect { described_class.new(user: person, company:, filters:) }.to raise_error(Pundit::NotAuthorizedError)
    expect { described_class.new(user: admin, company: create(:company), filters:) }.to raise_error(Pundit::NotAuthorizedError)
  end
end
