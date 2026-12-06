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
    expect_required_controls("name", "address1", "country", "state", "city", "zipcode", "currency")
    submit_btn = find("form button[type='submit']", text: "Add New Client")
    expect(submit_btn[:class]).to include("bg-primary")
    expect(submit_btn[:class]).not_to include("bg-gray-900")

    visit "/projects"
    click_button "New Project"
    expect(page).to have_css("label[for='client'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='project-name'] span.text-destructive", text: "*")
    expect_required_controls("client", "project-name")
    expect(page).to have_css("[role='radiogroup'][aria-labelledby='project-type-label'][aria-required='true']")

    visit "/team"
    click_button "Invite Member"
    expect(page).to have_css("label[for='invite-member-first-name'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-last-name'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-email'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='invite-member-role'] span.text-destructive", text: "*")
    expect_required_controls("invite-member-first-name", "invite-member-last-name",
      "invite-member-email", "invite-member-role")

    visit "/expenses"
    click_button "Add Expense"
    expect(page).to have_css("label[for='date'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='description'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='amount'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='currency'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='category'] span.text-destructive", text: "*")
    expect_required_controls("date", "description", "amount", "currency", "category")

    visit "/time-tracking"
    click_button "Add Entry"
    expect(page).to have_css("label[for='client'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='project'] span.text-destructive", text: "*")
    expect(page).to have_css("label[for='duration'] span.text-destructive", text: "*")
    expect_required_controls("client", "project", "duration")
  end

  it "labels the required duration and keeps the team role editable on mobile" do
    page.current_window.resize_to(375, 900)

    visit "/time-tracking"
    expect(page).to have_css("label", exact_text: admin.full_name)
    expect(page).to have_text("No time entries yet", wait: 10)
    click_button "Add Entry"
    expect(page).to have_css("input[id='Client']")
    expect(page).to have_css("label[for='mobile-duration'] span[aria-hidden='true']", text: "*")
    expect(page).to have_field("Time Spent", id: "mobile-duration")
    expect_required_controls("mobile-duration")

    visit "/team"
    click_button "Invite Member"
    find("#invite-member-email").send_keys(:tab)
    expect(page).to have_css("select#invite-member-role[aria-required='true']:focus")
    select "Admin", from: "invite-member-role"
    expect(page).to have_select("invite-member-role", selected: "Admin")
  end

  def expect_required_controls(*ids)
    ids.each do |id|
      expect(page).to have_css("##{id}[aria-required='true']")
    end
  end
end
