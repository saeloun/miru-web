# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pro feature sidebar and page title navigation", type: :system, js: true do
  let(:company) { create(:company, plan_tier: "free", billing_exempt: false) }
  let(:admin) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: admin, resigned_at: nil) }

  before do
    admin.add_role(:admin, company)
    page.current_window.resize_to(1400, 900)
    sign_in(admin)
  end

  def desktop_sidebar
    find("aside")
  end

  it "updates page title, feature banner, and active sidebar link between Reports and Analytics in both directions" do
    visit "/time-tracking"
    expect(page).to have_css("header h1", text: "Time Tracking")

    within(desktop_sidebar) { click_link "Reports" }
    expect(page).to have_current_path("/settings/billing?feature=reports")
    expect(page).to have_css("header h1", text: "Reports")
    expect(page).to have_text("Reports is a Pro feature")
    expect(desktop_sidebar).to have_css("a.text-primary", text: "Reports")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Analytics")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Billing")

    within(desktop_sidebar) { click_link "Analytics" }
    expect(page).to have_current_path("/settings/billing?feature=analytics")
    expect(page).to have_css("header h1", text: "Analytics")
    expect(page).to have_text("Analytics is a Pro feature")
    expect(page).not_to have_text("Reports is a Pro feature")
    expect(desktop_sidebar).to have_css("a.text-primary", text: "Analytics")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Reports")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Billing")

    visit "/time-tracking"
    expect(page).to have_css("header h1", text: "Time Tracking")

    within(desktop_sidebar) { click_link "Analytics" }
    expect(page).to have_current_path("/settings/billing?feature=analytics")
    expect(page).to have_css("header h1", text: "Analytics")
    expect(page).to have_text("Analytics is a Pro feature")
    expect(desktop_sidebar).to have_css("a.text-primary", text: "Analytics")

    within(desktop_sidebar) { click_link "Reports" }
    expect(page).to have_current_path("/settings/billing?feature=reports")
    expect(page).to have_css("header h1", text: "Reports")
    expect(page).to have_text("Reports is a Pro feature")
    expect(page).not_to have_text("Analytics is a Pro feature")
    expect(desktop_sidebar).to have_css("a.text-primary", text: "Reports")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Analytics")
  end

  it "preserves Reports title, banner, and active sidebar link on direct load" do
    visit "/settings/billing?feature=reports&source=link"
    expect(page).to have_current_path("/settings/billing?feature=reports&source=link")
    expect(page).to have_css("header h1", text: "Reports")
    expect(page).to have_text("Reports is a Pro feature")
    expect(desktop_sidebar).to have_css("a.text-primary", text: "Reports")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Analytics")
    expect(desktop_sidebar).not_to have_css("a.text-primary", text: "Billing")
  end
end
