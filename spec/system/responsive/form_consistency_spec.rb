# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Form required field indicators and CTA consistency", type: :system, js: true do
  let(:company) { create(:company, plan_tier: "pro") }
  let(:admin) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: admin, resigned_at: nil) }
  let!(:client) { create(:client, company:) }
  let!(:project) { create(:project, client:) }

  before do
    admin.add_role(:admin, company)
    page.current_window.resize_to(1400, 900)
    sign_in(admin)
  end

  it "renders required asterisks across core forms and uses primary CTA styling in Add New Client" do
    visit "/clients"
    click_button "Add New Client"
    expect(page).to have_css("label[for='name'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='address1'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='currency'] span.text-destructive", text: "*")
    submit_btn = find("form button[type='submit']", text: "Add New Client")
    expect(submit_btn[:class]).to include("bg-primary")
    expect(submit_btn[:class]).not_to include("bg-gray-900")

    visit "/projects"
    click_button "New Project"
    expect(page).to have_css("label[for='client'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='project-name'] span.text-destructive", text: "*")

    visit "/team"
    click_button "Invite Member"
    expect(page).to have_css("label[for='invite-member-first-name'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-last-name'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-email'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-role'] span.text-destructive", text: "*")

    visit "/expenses"
    click_button "Add Expense"
    expect(page).to have_css("label[for='date'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='description'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='amount'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='currency'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='category'] span.text-destructive", text: "*")

    visit "/time-tracking"
    click_button "Add Entry"
    expect(page).to have_css("label[for='client'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='project'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='duration'] span.text-destructive", text: "*")
  end
end
