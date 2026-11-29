# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Expense#update", type: :request do
  let(:company) { create(:company) }
  let(:expense) { create(:expense, company:, category_name: "Travel", vendor_name: "Jetway", user: admin) }
  let(:employee_expense) { create(:expense, company:, category_name: "Travel", vendor_name: "Jetway", user: employee) }

  let(:book_keeper) { create(:user, current_workspace_id: company.id) }
  let(:admin) { create(:user, current_workspace_id: company.id) }
  let(:employee) { create(:user, current_workspace_id: company.id) }

  before do
    create(:employment, company:, user: book_keeper)
    book_keeper.add_role :book_keeper, company

    create(:employment, company:, user: admin)
    admin.add_role :admin, company

    create(:employment, company:, user: employee)
    employee.add_role :employee, company
  end

  context "when user is an admin" do
    before do
      sign_in admin
    end

    it "preserves omitted notes and clears explicitly empty notes" do
      expense.update!(notes: "Keep this reimbursement note\nSecond line")

      send_request :patch, api_v1_expense_path(expense), params: {
        expense: { description: "Updated description" }
      }, headers: auth_headers(admin)

      expect(response).to have_http_status(:ok)
      expect(expense.reload.notes).to eq("Keep this reimbursement note\nSecond line")

      send_request :patch, api_v1_expense_path(expense), params: {
        expense: { notes: "" }
      }, headers: auth_headers(admin)

      expect(response).to have_http_status(:ok)
      expect(expense.reload.notes).to eq("")
    end

    it "updates the expense" do
      send_request :patch,
        api_v1_expense_path(expense),
        params: {
          expense: {
            description: "Updated description",
            amount: 420.50,
            currency: "inr"
          }
        },
        headers: auth_headers(admin)

      expect(response).to have_http_status(:ok)
      expect(json_response["notice"]).to eq(I18n.t("expenses.update"))

      expense.reload
      expect(expense.description).to eq("Updated description")
      expect(expense.amount.to_f).to eq(420.50)
      expect(expense.currency).to eq("INR")
    end

    it "appends multiple receipts without replacing existing attachments" do
      fixture = Rails.root.join("spec/support/fixtures/test-image.png")
      expense.receipts.attach(io: File.open(fixture), filename: "original.png", content_type: "image/png")
      original_receipt = expense.receipts.first.id

      patch api_v1_expense_path(expense), params: {
        expense: { receipts: [
          Rack::Test::UploadedFile.new(fixture, "image/png"),
          Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf")
        ] }
      }

      expect(response).to have_http_status(:ok)
      expect(expense.reload.receipts.count).to eq(3)
      expect(expense.receipts.ids).to include(original_receipt)
    end
  end

  context "when the user is an employee" do
    before do
      sign_in employee
      send_request :patch,
        api_v1_expense_path(employee_expense),
        params: { expense: { description: "Updated reimbursement" } },
        headers: auth_headers(employee)
    end

    it "is permitted to update their own expense" do
      expect(response).to have_http_status(:ok)
      employee_expense.reload
      expect(employee_expense.description).to eq("Updated reimbursement")
    end

    it "cannot update their own approved expense" do
      employee_expense.update!(status: :approved)

      send_request :patch,
        api_v1_expense_path(employee_expense),
        params: { expense: { amount: 1 } },
        headers: auth_headers(employee)

      expect(response).to have_http_status(:forbidden)
      expect(employee_expense.reload.amount).not_to eq(1)
    end
  end

  context "when the user is a book keeper" do
    before do
      sign_in book_keeper
      send_request :patch,
        api_v1_expense_path(expense),
        params: { expense: { description: "Bookkeeper review" } },
        headers: auth_headers(book_keeper)
    end

    it "is permitted to update an expense" do
      expect(response).to have_http_status(:ok)
    end
  end

  context "when unauthenticated" do
    it "is not permitted to update an expense" do
      send_request :patch, api_v1_expense_path(expense), params: { expense: {} }

      expect(response).to have_http_status(:unauthorized)
      expect(json_response["error"]).to eq(I18n.t("devise.failure.unauthenticated"))
    end
  end
end
