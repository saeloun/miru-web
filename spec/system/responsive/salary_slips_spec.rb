# frozen_string_literal: true

require "rails_helper"
require "base64"
require "tmpdir"
require Rails.root.join("spec/mailers/previews/salary_slip_mailer_preview")

RSpec.describe "Salary-slip browser workflows", type: :system, js: true do
  let(:company) { create(:company) }
  let(:admin) { create(:user, current_workspace: company) }
  let(:employee) { create(:user, current_workspace: company) }
  let!(:admin_employment) { create(:employment, company:, user: admin, resigned_at: nil) }
  let!(:employment) { create(:employment, company:, user: employee, resigned_at: nil) }
  let(:draft_slip) do
    employment.salary_slips.create!(uploaded_by: admin, source: "Approved provider", pay_month: "2026-09-01",
      file: { io: File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")),
              filename: "approved.pdf", content_type: "application/pdf" })
  end

  before do
    admin.add_role(:admin, company)
    employee.add_role(:employee, company)
  end

  it "renders the synthetic private-link email on desktop and mobile" do
    mail = SalarySlipMailerPreview.new.published
    visit "data:text/html;base64,#{Base64.strict_encode64(mail.html_part.body.decoded)}"
    [1400, 390].each do |width|
      page.current_window.resize_to(width, 844)
      expect(page).to have_content("Synthetic Preview Studio")
      expect(page).to have_link("View salary slip", href: /company_id=123.*month=2026-09/)
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      page.save_screenshot(Rails.root.join("tmp", "salary-slip-email-#{width}.png"))
    end
  end

  it "opens legacy membership history, confirms the exact email and keeps staff controls private" do
    admin_employment.update_columns(joined_at: nil)
    employment.update_columns(joined_at: nil)
    slip = draft_slip
    slip.publish!(actor: admin)
    second = employment.salary_slips.create!(uploaded_by: admin, source: "Approved provider", pay_month: "2026-08-01",
      file: { io: File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")),
              filename: "august.pdf", content_type: "application/pdf" })
    second.publish!(actor: admin)
    sign_in(admin)
    console_errors = []
    page.driver.browser.on("Runtime.consoleAPICalled") do |event|
      console_errors << event if event["type"] == "error"
    end
    with_forgery_protection do
      visit "/salary-slips?company_id=#{company.id}&month=2026-09"
      expect(page).to have_css("tbody tr", count: 1)
      click_button "Email employee"
      within("[role='dialog']") do
        expect(page).to have_content(employee.email)
        expect(page).to have_content("2026-09")
        click_button "Confirm"
      end
      expect(page).to have_css("[role='status']", text: "Email queued")
      page.save_screenshot(Rails.root.join("tmp", "salary-slip-email-queued.png"))
      expect(page).to have_css("button:focus", text: "Email employee", exact_text: true)
      sign_in(employee)
      visit "/salary-slips"
      expect(page).to have_css("tbody tr", count: 2)
      expect(page).not_to have_button("Email employee")
      expect(page).not_to have_field("PDF documents")
      expect(console_errors).to be_empty
      visit "/salary-slips?company_id=#{company.id + 1}&month=2026-09"
      expect(page).to have_css("[role='alert']", text: "another workspace")
      expect(page).not_to have_css("tbody tr")
    end
  end

  it "explains an unavailable PDF without hiding the published slip or leaving download disabled" do
    slip = draft_slip
    slip.publish!(actor: admin)
    slip.file.blob.service.delete(slip.file.blob.key)
    sign_in(employee)
    with_forgery_protection do
      visit "/salary-slips"
      click_button "Download"
      expect(page).to have_css("[role='alert']", text: "Document is unavailable. Please contact your workspace administrator.")
      expect(page).to have_button("Download", disabled: false)
      expect(page).to have_css("tbody tr", text: "Published")
    end
  end

  it "identifies the exact slip before deleting it and preserves another slip for the same month" do
    slip = draft_slip
    previous = employment.salary_slips.create!(uploaded_by: admin, source: "Original provider", pay_month: slip.pay_month,
      file: { io: File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")),
              filename: "original.pdf", content_type: "application/pdf" })
    previous.publish!(actor: admin)
    slip.publish!(actor: admin)
    salary_slip_delete_paths = lambda do
      page.driver.network_traffic.filter_map do |exchange|
        request = exchange.request
        next unless request&.method == "DELETE"

        path = URI.parse(request.url).path
        path if path.start_with?("/api/v1/salary_slips/")
      end
    end

    with_forgery_protection do
      sign_in(employee)
      visit "/salary-slips"
      within("tbody tr", text: "approved.pdf", wait: 30) do
        expect(page).not_to have_button("Delete")
      end

      sign_in(admin)
      visit "/salary-slips"
      expect(page).to have_css("tbody tr", text: "original.pdf", wait: 30)
      within("tbody tr", text: "approved.pdf") { click_button "Delete", exact: true }
      within("[role='dialog']", text: "Delete salary slip") do |dialog|
        expect(page).to have_content("approved.pdf")
        expect(page).to have_content("Approved provider")
        expect(page).to have_content("Published")
        expect(page).not_to have_content("original.pdf")
        description_id = dialog["aria-describedby"]
        expect(page).to have_css("[id='#{description_id}']", text: "Permanently delete this salary slip and its PDF")
        page.save_screenshot(Rails.root.join("tmp", "salary-slip-delete-confirmation.png"))
        click_button "Cancel"
      end
      expect(page).not_to have_css("[role='dialog']")
      within("tbody tr", text: "approved.pdf") do
        expect(page).to have_css("button:focus", text: "Delete", exact_text: true)
      end
      expect(SalarySlip.exists?(slip.id)).to be(true)
      expect(salary_slip_delete_paths.call).to be_empty

      page.current_window.resize_to(390, 844)
      page.document.synchronize do
        unless page.evaluate_script("window.innerWidth === 390")
          raise Capybara::ExpectationNotMet, "The salary slips viewport did not settle at 390px"
        end
      end
      visit "/salary-slips"
      expect(page).to have_css("tbody tr", text: "original.pdf", wait: 30)
      within("tbody tr", text: "approved.pdf") do
        delete_button = find_button("Delete", exact: true)
        delete_button.execute_script("this.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })")
        find_button("Delete", exact: true, obscured: false).click
      end
      within("[role='dialog']", text: "Delete salary slip") do
        expect(page).to have_content("approved.pdf")
        expect(page).not_to have_content("original.pdf")
        expect(salary_slip_delete_paths.call).to be_empty
        page.save_screenshot(Rails.root.join("tmp", "salary-slip-delete-confirmation-mobile.png"))
        click_button "Delete salary slip", exact: true
      end
      expect(page).not_to have_css("[role='dialog']")
      expect(page).not_to have_css("tbody tr", text: "approved.pdf")
      expect(page).to have_css("tbody tr", text: "original.pdf")
      expect(SalarySlip.exists?(slip.id)).to be(false)
      expect(previous.reload.status).to eq("withdrawn")
      expect(salary_slip_delete_paths.call).to eq(["/api/v1/salary_slips/#{slip.id}"])

      sign_in(employee)
      visit "/salary-slips"
      expect(page).to have_text("No salary slips match this period.", wait: 30)
      expect(page).not_to have_css("tbody tr", text: "approved.pdf")
    end
  end

  it "shows a competing withdrawal's publication error inside the still-open confirmation" do
    slip = draft_slip
    sign_in(admin)
    with_forgery_protection do
      visit "/salary-slips"
      click_button "Publish salary slip"
      slip.withdraw!(actor: admin)
      within("[role='dialog']") do
        click_button "Confirm"
        expect(page).to have_css("[role='alert']", text: "Import a new revision instead of republishing a withdrawn slip")
        expect(page).to have_button("Cancel", disabled: false)
      end
      click_button "Cancel"
      expect(page).not_to have_css("[role='dialog']")
      expect(page).to have_css("[role='alert']", text: "Import a new revision instead of republishing a withdrawn slip")
      click_button "Withdraw salary slip"
      within("[role='dialog']") { expect(page).not_to have_css("[role='alert']") }
      expect(slip.reload.status).to eq("withdrawn")
    end
  end

  it "restores focus after confirmation dismissal and uses the heading when publication removes its opener" do
    slip = draft_slip
    sign_in(admin)
    with_forgery_protection do
      visit "/salary-slips"
      click_button "Publish salary slip"
      find_button("Close").send_keys(:escape)
      expect(page).not_to have_css("[role='dialog']")
      expect(page).to have_css("button:focus", text: "Publish salary slip", exact_text: true)
      click_button "Publish salary slip"
      within("[role='dialog']") { click_button "Cancel" }
      expect(page).to have_css("button:focus", text: "Publish salary slip", exact_text: true)
      click_button "Publish salary slip"
      within("[role='dialog']") { click_button "Confirm" }
      expect(page).not_to have_css("[role='dialog']")
      expect(page).to have_css("tbody tr", text: "Published")
      expect(page).to have_css("h1:focus", text: "Salary slips", exact_text: true)
      expect(slip.reload.status).to eq("published")
    end
  end

  it "preserves assigned PDFs when a replacement selection exceeds the file limits" do
    sign_in(admin)
    with_forgery_protection do
      visit "/salary-slips"
      fill_in "Payroll provider or source", with: "Approved payroll provider"
      Dir.mktmpdir("salary-slip-limits") do |directory|
        queued = File.join(directory, "queued.pdf")
        FileUtils.cp(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), queued)
        oversized = File.join(directory, "oversized.pdf")
        File.open(oversized, "wb") { |file| file.truncate(5.megabytes + 1) }
        too_many = Array.new(21) do |index|
          File.join(directory, "replacement-#{index}.pdf").tap { |path| FileUtils.cp(queued, path) }
        end
        attach_file "PDF documents", queued
        find("[aria-label='Employee queued.pdf']").click
        find("[role='option']", text: "#{employee.full_name} (#{employee.email})", exact_text: true).click
        page.execute_script(<<~JS, find("input[aria-label='Pay month queued.pdf']"))
          const input = arguments[0];
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(input, "2026-09");
          input.dispatchEvent(new Event("input", { bubbles: true }));
        JS
        expect(page).to have_button("Save drafts", disabled: false)
        [oversized, too_many].each do |selection|
          attach_file "PDF documents", selection
          expect(page).to have_css("[role='alert']", text: "20 PDFs")
          expect(find("input[aria-label='Pay month queued.pdf']").value).to eq("2026-09")
          expect(find("[aria-label='Employee queued.pdf']")).to have_text(employee.full_name)
          expect(page).to have_button("Save drafts", disabled: false)
        end
        click_button "Save drafts"
        expect(page).to have_css("tbody tr", text: "queued.pdf", count: 1)
        expect(employment.salary_slips.count).to eq(1)
      end
    end
  end

  it "saves later valid PDFs after a failed row and allows removing and reselecting the same file" do
    sign_in(admin)
    with_forgery_protection do
      visit "/salary-slips"
      fill_in "Payroll provider or source", with: "Approved payroll provider"
      Dir.mktmpdir("salary-slip-batch") do |directory|
        files = %w[first.pdf invalid.pdf last.pdf].map { |name| File.join(directory, name) }
        [files.first, files.last].each { |path| FileUtils.cp(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), path) }
        File.write(files[1], "Not a PDF")
        attach_file "PDF documents", files
        files.zip(%w[2026-09 2026-08 2026-07]).each do |path, month|
          filename = File.basename(path)
          find("[aria-label='Employee #{filename}']").click
          find("[role='option']", text: "#{employee.full_name} (#{employee.email})", exact_text: true).click
          month_input = find("input[aria-label='Pay month #{filename}']")
          # Cuprite's text setter does not commit native month inputs.
          page.execute_script(<<~JS, month_input, month)
            const [input, value] = arguments;
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(input, value);
            input.dispatchEvent(new Event("input", { bubbles: true }));
          JS
        end
        click_button "Save drafts"
        expect(page).to have_css("tbody tr", text: "Draft", count: 2)
        expect(page).to have_content("invalid.pdf: File must be a PDF")
        expect(find("input[aria-label='Pay month invalid.pdf']").value).to eq("2026-08")
        expect(find("[aria-label='Employee invalid.pdf']")).to have_text(employee.full_name)
        expect(page).to have_css("button[aria-label='Remove invalid.pdf']:not(:disabled)")
        expect(page).not_to have_css("button[aria-label='Remove first.pdf']")
        expect(page).not_to have_css("button[aria-label='Remove last.pdf']")
        find("button[aria-label='Remove invalid.pdf']").click
        attach_file "PDF documents", files[1]
        expect(page).to have_css("button[aria-label='Remove invalid.pdf']")
        expect(find("#slip-files").value).to eq("")
      end
    end
  end

  it "shows only the employee's published slip on mobile without management actions or page overflow" do
    [admin_employment, employment].each do |membership|
      slip = membership.salary_slips.new(uploaded_by: admin, source: "Approved payroll provider", pay_month: "2026-09-01")
      slip.file.attach(io: File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")),
        filename: "employment-#{membership.id}.pdf", content_type: "application/pdf")
      slip.save!
      slip.publish!(actor: admin)
    end
    sign_in(employee)
    with_forgery_protection do
      page.current_window.resize_to(390, 844)
      visit "/salary-slips"
      expect(page).to have_css("tbody tr", count: 1)
      expect(page).to have_content("employment-#{employment.id}.pdf")
      expect(page).not_to have_content("employment-#{admin_employment.id}.pdf")
      expect(page).to have_button("Download")
      expect(page).not_to have_button("Publish salary slip")
      expect(page).not_to have_button("Withdraw salary slip")
      expect(page).not_to have_field("PDF documents")
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
    end
  end
end
