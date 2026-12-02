# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Dashboard shell tab title and workspace deduplication", type: :system, js: true do
  let(:company) { create(:company, plan_tier: "pro") }
  let(:admin) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: admin, resigned_at: nil) }

  before do
    admin.add_role(:admin, company)
    page.current_window.resize_to(1400, 900)
    sign_in(admin)
  end

  it "syncs document.title with the active route and fetches /api/v1/workspaces only once" do
    visit "/time-tracking"
    expect(page).to have_css("header h1", text: "Time Tracking")
    expect(page).to have_title("Time Tracking | Miru")
    expect(page).to have_css("aside", text: company.name)

    workspace_requests = page.evaluate_script(
      "performance.getEntriesByType('resource').filter(e => e.name.includes('/api/v1/workspaces')).length"
    )
    expect(workspace_requests).to eq(1)

    within(find("aside")) { click_link "Invoices" }
    expect(page).to have_css("header h1", text: "Invoices")
    expect(page).to have_title("Invoices | Miru")
  end
end
