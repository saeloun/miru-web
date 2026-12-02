# frozen_string_literal: true

require "rails_helper"

RSpec.describe Expenses::FetchService do
  describe "#process" do
    let(:company) { create(:company) }
    let(:admin) { create(:user, current_workspace_id: company.id) }
    let(:employee) { create(:user, current_workspace_id: company.id) }
    let!(:admin_expense) do
      create(:expense,
        company:,
        user: admin,
        expense_type: :business,
        vendor_name: "Jetway",
        date: Date.current)
    end
    let!(:employee_expense) do
      create(:expense,
        company:,
        user: employee,
        expense_type: :personal,
        vendor_name: "Cafe 21",
        date: Date.current - 1.day)
    end

    before do
      create(:employment, company:, user: admin)
      create(:employment, company:, user: employee)
      admin.add_role :admin, company
      employee.add_role :employee, company
    end

    it "returns all company expenses for admins" do
      result = described_class.new(company, admin, { page: 1, expenses_per_page: 10 }).process

      expect(result[:expenses].map(&:id)).to eq([employee_expense.id, admin_expense.id])
      expect(result[:categories]).to eq(ExpenseCategory::DEFAULT_CATEGORIES.map { |category| { name: category[:name] } })
    end

    it "returns only the current employee expenses for employees" do
      result = described_class.new(company, employee, { page: 1, expenses_per_page: 10 }).process

      expect(result[:expenses].map(&:id)).to eq([employee_expense.id])
    end

    it "summarizes expenses in the company base currency" do
      allow(CurrencyConversionService).to receive(:get_exchange_rate).and_return(0.0125)
      company.update!(base_currency: "USD")
      admin_expense.update!(amount: 8_000, currency: "INR")
      employee_expense.update!(amount: 50, currency: "USD")

      result = described_class.new(company, admin, {}).process

      expect(result[:summary]).to include(base_currency: "USD", total_amount: 150, business_amount: 100, personal_amount: 50)
    end

    it "counts only expenses recorded in the current month for this_month_count" do
      travel_to Time.zone.local(2026, 12, 15, 12, 0, 0) do
        admin_expense.update!(date: Date.new(2026, 12, 15))
        employee_expense.update!(date: Date.new(2026, 12, 1))
        create(:expense, company:, user: admin, date: Date.new(2026, 11, 30))
        create(:expense, company:, user: admin, date: Date.new(2027, 1, 1))

        result = described_class.new(company, admin, {}).process

        expect(result[:summary][:this_month_count]).to eq(2)
        expect(result[:pagination_details][:total]).to eq(4)
      end
    end

    it "applies the expense type filter" do
      result = described_class.new(company, admin, { page: 1, expenses_per_page: 10, expense_type: "personal" }).process

      expect(result[:expenses].map(&:id)).to eq([employee_expense.id])
    end

    it "applies a date range filter" do
      result = described_class.new(
        company,
        admin,
        { page: 1, expenses_per_page: 10, from: (Date.current - 2.days).to_s, to: (Date.current - 1.day).to_s }
      ).process

      expect(result[:expenses].map(&:id)).to eq([employee_expense.id])
    end

    it "returns real pagination metadata" do
      create_list(:expense, 30, company:, user: admin, expense_type: :business)

      result = described_class.new(company, admin, { page: 2, per: 25 }).process

      expect(result[:expenses].count).to eq(7)
      expect(result[:pagination_details]).to include(
        page: 2,
        pages: 2,
        prev: 1,
        next: nil,
        first: false,
        last: true,
        total: 32
      )
    end
  end
end
