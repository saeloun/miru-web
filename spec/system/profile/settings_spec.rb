# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Profile Settings", type: :system, js: true do
  let(:company) { create(:company, name: "TestCorp", date_format: "DD-MM-YYYY") }
  let(:user) do
    create(:user,
      first_name: "Jane",
      last_name: "Doe",
      email: "jane.doe@example.com",
      personal_email_id: "jane.personal@example.com",
      date_of_birth: Date.new(1992, 4, 10),
      social_accounts: {
        github_url: "https://github.com/janedoe",
        linkedin_url: "https://linkedin.com/in/janedoe"
      },
      current_workspace_id: company.id)
  end

  before do
    create(:employment, company:, user:, designation: "Senior Engineer", employment_type: "Salaried", resigned_at: nil)
    user.add_role :admin, company
    sign_in(user)
  end

  it "shows personal profile details" do
    with_forgery_protection do
      visit "/settings/profile"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Personal Information", wait: 10)
      expect(page).to have_content("Jane", wait: 10)
      expect(page).to have_content("Doe", wait: 10)
      expect(page).to have_content("jane.doe@example.com", wait: 10)
      expect(page).to have_button("Edit", wait: 10)
    end
  end

  it "shows logout in the dashboard header and profile account settings" do
    with_forgery_protection do
      visit "/dashboard"

      expect(page).to have_css("#react-root", wait: 10)
      within("header") do
        expect(page).to have_css('button[aria-label="Logout"]', wait: 10)
      end

      visit "/settings/profile"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_css("[data-testid='profile-account-card']", wait: 10)
      within("[data-testid='profile-account-card']") do
        expect(page).to have_content("Account")
        expect(page).to have_css("[data-testid='profile-settings-logout-button']")
      end
    end
  end

  it "renders the profile logout action as a subtle destructive control" do
    with_forgery_protection do
      visit "/settings/profile"

      logout_button_selector = "[data-testid='profile-settings-logout-button']"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_css(logout_button_selector, wait: 10)

      logout_button = find(logout_button_selector)
      logout_classes = logout_button[:class]
      logout_styles = page.evaluate_script(<<~JS)
        (() => {
          const button = document.querySelector("#{logout_button_selector}");
          const styles = window.getComputedStyle(button);

          return {
            backgroundColor: styles.backgroundColor,
            color: styles.color
          };
        })();
      JS

      expect(logout_classes).to include("border-destructive/30")
      expect(logout_classes).to include("text-destructive")
      expect(logout_classes).to include("hover:bg-destructive/10")
      expect(logout_classes).not_to include("bg-red-500")
      expect(logout_classes).not_to include("text-white")
      expect(logout_styles["backgroundColor"]).not_to eq("rgb(239, 68, 68)")
    end
  end

  it "boots the app in the user's saved locale" do
    user.update!(locale: "hi")

    with_forgery_protection do
      visit "/settings/profile"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("हिन्दी", wait: 10)
      expect(page).to have_content("व्यक्तिगत जानकारी", wait: 10)
      expect(page).to have_content("व्यक्तिगत सेटिंग्स", wait: 10)
      expect(page).to have_content("कंपनी सेटिंग्स", wait: 10)
      expect(page).to have_content("प्रोफ़ाइल", wait: 10)
      expect(page).to have_content("प्राथमिकताएँ", wait: 10)
      expect(page).to have_content("अवकाश", wait: 10)
      expect(page).to have_content("छुट्टियों का कैलेंडर", wait: 10)
      expect(page).to have_button("संपादित करें", wait: 10)

      click_button "संपादित करें"

      expect(page).to have_current_path("/settings/profile/edit", wait: 10)
      expect(page).to have_button("रद्द करें", wait: 10)
      expect(page).to have_button("अपडेट करें", wait: 10)

      visit "/settings/preferences"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("ईमेल प्राथमिकताएं", wait: 10)
      expect(page).to have_content("साप्ताहिक टाइमशीट रिमाइंडर", wait: 10)

      visit "/settings/notifications"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("सूचना सेटिंग्स", wait: 10)
      expect(page).to have_content("ईमेल सूचनाएं", wait: 10)
      expect(page).to have_content("साप्ताहिक ईमेल रिमाइंडर", wait: 10)

      visit "/settings/employment"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("रोजगार विवरण", wait: 10)
      expect(page).to have_content("वर्तमान रोजगार", wait: 10)
      expect(page).to have_content("कर्मचारी आईडी", wait: 10)

      click_button "संपादित करें"

      expect(page).to have_current_path("/settings/employment/edit", wait: 10)
      expect(page).to have_content("रोजगार विवरण", wait: 10)
      expect(page).to have_field("employee_id", wait: 10)
      expect(page).to have_content("कर्मचारी आईडी", wait: 10)
      expect(page).to have_content("रोजगार प्रकार", wait: 10)
    end
  end

  it "shows employment details" do
    with_forgery_protection do
      visit "/settings/employment"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Current Employment", wait: 10)
    end
  end

  it "shows organization and admin setting pages" do
    with_forgery_protection do
      visit "/settings/organization"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("TestCorp", wait: 10)

      visit "/settings/preferences"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Email Preferences", wait: 10)
      expect(page).to have_content("Weekly Timesheet Reminder", wait: 10)

      visit "/settings/notifications"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Notification Settings", wait: 10)
      expect(page).to have_content("Email Notifications", wait: 10)

      visit "/settings/holidays"
      expect(page).to have_css("#react-root", wait: 10)

      visit "/settings/leaves"
      expect(page).to have_css("#react-root", wait: 10)

      visit "/settings/payment"
      expect(page).to have_css("#react-root", wait: 10)
    end
  end

  it "re-enables the monthly digest when resubscribing to emails" do
    save_entered = Queue.new
    release_save = Queue.new
    allow_any_instance_of(Api::V1::TeamMembers::NotificationPreferencesController).to receive(:update).and_wrap_original do |action|
      result = action.call
      save_entered << true
      Timeout.timeout(10) { release_save.pop }
      result
    end

    with_forgery_protection do
      visit "/settings/preferences"

      expect(page).to have_css("#react-root", wait: 10)
      click_button "Unsubscribe from All Emails"
      click_button "Yes, Unsubscribe from All"
      click_button "Save Changes"

      Timeout.timeout(10) { save_entered.pop }
      expect(page).to have_button("Re-enable Email Notifications", disabled: true)
      page.save_screenshot(Rails.root.join("tmp/capybara/preferences-save-pending.png"))
      release_save << true
      expect(page).to have_button("Re-enable Email Notifications", wait: 10)
      click_button "Re-enable Email Notifications"

      expect(page).to have_content("Monthly Cash Flow Digest", wait: 10)
      monthly_switch = all('button[role="switch"]', wait: 10).last

      expect(monthly_switch["aria-checked"]).to eq("true")

      click_button "Save Changes"
      Timeout.timeout(10) { save_entered.pop }
      expect(page).to have_css('button[role="switch"][disabled]', count: 5)
      expect(page).to have_button("Unsubscribe from All Emails", disabled: true)
      release_save << true
      expect(page).not_to have_button("Save Changes")
      expect(page).to have_button("Unsubscribe from All Emails", wait: 10)
      expect(NotificationPreference.find_by!(user:, company:).monthly_report_digest_enabled).to be(true)
    end
  ensure
    release_save << true if release_save
  end

  it "lets an employee access personal settings pages" do
    employee_user = create(:user,
      first_name: "John",
      last_name: "Worker",
      email: "john.worker@example.com",
      current_workspace_id: company.id)
    create(:employment, company:, user: employee_user, designation: "Junior Developer", employment_type: "Contractor")
    employee_user.add_role :employee, company
    sign_in(employee_user)

    with_forgery_protection do
      visit "/settings/profile"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("John", wait: 10)
      expect(page).to have_content("john.worker@example.com", wait: 10)

      visit "/settings/employment"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Current Employment", wait: 10)
    end
  end

  it "lets a book keeper access personal settings pages" do
    book_keeper_user = create(:user,
      first_name: "Ava",
      last_name: "Finance",
      email: "ava.finance@example.com",
      current_workspace_id: company.id)
    create(:employment, company:, user: book_keeper_user, designation: "Book Keeper", employment_type: "Salaried")
    book_keeper_user.add_role :book_keeper, company
    sign_in(book_keeper_user)

    with_forgery_protection do
      visit "/settings/profile"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Ava", wait: 10)
      expect(page).to have_content("ava.finance@example.com", wait: 10)

      visit "/settings/employment"
      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Current Employment", wait: 10)
    end
  end

  it "shows passkey controls on the security settings card" do
    with_forgery_protection do
      visit "/settings/profile/edit"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Passkeys", wait: 10)
      expect(page).to have_content("Add a passkey for this account", wait: 10)
      expect(page).to have_button("Add passkey", wait: 10)
      expect(page).to have_content("Use passkeys for two-factor verification", wait: 10)
      expect(page).to have_content("Authenticator app", wait: 10)
      expect(page).to have_button("Set up authenticator", wait: 10)
    end
  end

  it "prefills existing values on the profile edit page" do
    with_forgery_protection do
      visit "/settings/profile/edit"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_field("first_name", with: "Jane", wait: 10)
      expect(page).to have_field("last_name", with: "Doe")
      expect(page).to have_field("email_id", with: "jane.personal@example.com")
      expect(page).to have_field("date_of_birth", with: "10-04-1992")
      expect(page).to have_field("linkedin", with: "https://linkedin.com/in/janedoe")
      expect(page).to have_field("github", with: "https://github.com/janedoe")
    end
  end

  it "discards unsaved profile edits when cancel is clicked" do
    with_forgery_protection do
      visit "/settings/profile/edit"

      expect(page).to have_css("#react-root", wait: 10)
      fill_in "first_name", with: "Janet"
      fill_in "linkedin", with: "https://linkedin.com/in/unsaved-change"

      click_button "Cancel"

      expect(page).to have_current_path("/settings/profile", wait: 10)
      expect(page).to have_content("Jane Doe", wait: 10)
      expect(page).to have_content("https://linkedin.com/in/janedoe", wait: 10)
      expect(page).not_to have_content("https://linkedin.com/in/unsaved-change")
    end
  end

  [1440, 375].each do |width|
    it "saves personal details through the form and reloads both profile views at #{width}px" do
      page.current_window.resize_to(width, 1000)

      with_forgery_protection do
        visit "/settings/profile/edit"
        expect(page).to have_field("email_id", with: "jane.personal@example.com", wait: 10)
        find("#date_of_birth").click
        within(".react-datepicker") do
          find_all("select")[1].select("1993")
          find_all("select")[0].select("Nov")
          find(".react-datepicker__day--012:not(.react-datepicker__day--outside-month)").click
        end
        fill_in "email_id", with: "jane.updated@example.com"
        find("input[type='tel']").set("+14155550123")
        fill_in "address_line_1", with: "2461 Synthetic Street"
        fill_in "address_line_2", with: "QA Apartment 2"
        if width < 768
          country_input = find("input[name='current_country_select']", visible: false)
            .ancestor(".field-outline").find("[role='combobox']")
          page.scroll_to(country_input, align: :center)
          country_input.set("India")
        else
          find("#current_country_select").click
        end
        find("[role='option']", text: "India", exact_text: true).click
        if width < 768
          expect(page).to have_css("input[name='current_country_select'][value='IN']", visible: false)
        else
          expect(page).to have_button("India", id: "current_country_select")
        end
        fill_in "state", with: "Maharashtra"
        fill_in "city", with: "Pune"
        fill_in "zipcode", with: "411001"
        fill_in "linkedin", with: "https://linkedin.com/in/jane-updated"
        fill_in "github", with: "https://github.com/jane-updated"
        click_button(width < 768 ? "Save" : "Update", exact: true)
        expect(page).to have_field("Current password", wait: 10)
        fill_in "Current password", with: "Password123!"
        click_button "Continue", exact: true

        expect(page).to have_current_path("/settings/profile", wait: 10)
        visit "/settings/profile"
        expect(page).to have_content("Born November 12, 1993", wait: 10)
        expect(page).to have_content("jane.updated@example.com")
        expect(page).to have_content("+14155550123")
        expect(page).to have_content("https://linkedin.com/in/jane-updated")
        expect(page).to have_content("https://github.com/jane-updated")
        expect(page).to have_content("2461 Synthetic Street")

        visit "/settings/employee-records"
        ["1993-11-12", "jane.updated@example.com", "+14155550123",
         "https://linkedin.com/in/jane-updated", "https://github.com/jane-updated",
         "2461 Synthetic Street", "QA Apartment 2", "Pune", "Maharashtra", "IN", "411001"].each do |value|
          expect(page).to have_content(value, wait: 10)
        end
        expect(user.reload).to have_attributes(date_of_birth: Date.new(1993, 11, 12),
          personal_email_id: "jane.updated@example.com", phone: "+14155550123")
        expect(user.addresses.find_by!(address_type: "current")).to have_attributes(
          address_line_1: "2461 Synthetic Street", address_line_2: "QA Apartment 2", city: "Pune",
          state: "Maharashtra", country: "IN", pin: "411001")
      end
    end
  end

  it "shows saved social profiles and address after refresh" do
    with_forgery_protection do
      response = page.evaluate_async_script(<<~JS, user.id)
        const [userId, done] = arguments;

        const token =
          document.querySelector('[name="csrf-token"]')?.getAttribute("content") || "";
        const headers = {
          "Content-Type": "application/json",
          Accept: "application/json",
          "X-CSRF-TOKEN": token
        };

        const updateProfile = fetch("/api/v1/profile", {
          method: "PUT",
          headers,
          credentials: "same-origin",
          body: JSON.stringify({
            user: {
              social_accounts: {
                linkedin_url: "https://linkedin.com/in/jane-refresh",
                github_url: "https://github.com/jane-refresh"
              }
            }
          })
        });

        const upsertAddress = fetch(`/api/v1/users/${userId}/addresses`, {
          method: "GET",
          headers: { Accept: "application/json", "X-CSRF-TOKEN": token },
          credentials: "same-origin"
        })
          .then(async indexResponse => {
            const indexData = await indexResponse.json();
            const currentAddress = (indexData.addresses || []).find(
              address => address.address_type === "current"
            );

            const payload = {
              address: {
                address_type: "current",
                address_line_1: "2146 Test Street",
                address_line_2: "Suite 10",
                city: "Pune",
                state: "MH",
                country: "IN",
                pin: "411001"
              }
            };

            if (currentAddress?.id) {
              return fetch(`/api/v1/users/${userId}/addresses/${currentAddress.id}`, {
                method: "PUT",
                headers,
                credentials: "same-origin",
                body: JSON.stringify(payload)
              });
            }

            return fetch(`/api/v1/users/${userId}/addresses`, {
              method: "POST",
              headers,
              credentials: "same-origin",
              body: JSON.stringify(payload)
            });
          });

        Promise.all([updateProfile, upsertAddress])
          .then(async ([profileResponse, addressResponse]) => {
            done({
              profile_status: profileResponse.status,
              address_status: addressResponse.status,
              ok: profileResponse.ok && addressResponse.ok
            });
          })
          .catch(error => done({ ok: false, error: String(error) }));
      JS

      expect(response["ok"]).to eq(true)

      visit "/settings/profile"
      expect(page).to have_current_path("/settings/profile", wait: 10)
      expect(page).to have_content("https://linkedin.com/in/jane-refresh", wait: 10)
      expect(page).to have_content("https://github.com/jane-refresh", wait: 10)
      expect(page).to have_content("2146 Test Street", wait: 10)

      visit "/settings/profile"
      expect(page).to have_current_path("/settings/profile", wait: 10)
      expect(page).to have_content("https://linkedin.com/in/jane-refresh", wait: 10)
      expect(page).to have_content("https://github.com/jane-refresh", wait: 10)
      expect(page).to have_content("2146 Test Street", wait: 10)
    end
  end

  it "shows a saved date of birth on the profile summary" do
    with_forgery_protection do
      response = page.evaluate_async_script(<<~JS, "1993-11-12T00:00:00.000Z")
        const [dateOfBirth, done] = arguments;

        fetch("/api/v1/profile", {
          method: "PUT",
          headers: {
            "Content-Type": "application/json",
            Accept: "application/json"
          },
          credentials: "same-origin",
          body: JSON.stringify({ user: { date_of_birth: dateOfBirth } })
        })
          .then(async response => {
            const data = await response.json();
            done({ ok: response.ok, status: response.status, data });
          })
          .catch(error => done({ ok: false, error: String(error) }));
      JS

      expect(response["ok"]).to eq(true)

      visit "/settings/profile"

      expect(page).to have_current_path("/settings/profile", wait: 10)
      expect(page).to have_content("Born November 12, 1993", wait: 10)
      expect(page).not_to have_content("Born Invalid Date", wait: 5)
    end
  end

  it "hides billing notification controls for employees" do
    employee_user = create(:user,
      first_name: "John",
      last_name: "Worker",
      email: "john.worker@example.com",
      current_workspace_id: company.id)
    create(:employment, company:, user: employee_user, designation: "Junior Developer", employment_type: "Contractor")
    employee_user.add_role :employee, company
    sign_in(employee_user)

    with_forgery_protection do
      visit "/settings/preferences"

      expect(page).to have_css("#react-root", wait: 10)
      expect(page).to have_content("Weekly Timesheet Reminder", wait: 10)
      expect(page).to have_content("Missing Entry Reminders", wait: 10)
      expect(page).not_to have_content("Billing Notifications")
      expect(page).not_to have_content("Invoice Email Notifications")
      expect(page).not_to have_content("Payment Email Notifications")
    end
  end
end
