# frozen_string_literal: true

require "rails_helper"

RSpec.describe "India payroll accounts handoff", type: :system, js: true do
  include_context "approved mercury consultant payroll"

  let(:console_errors) { [] }
  let(:mailbox) { "accounts@example.test" }
  let(:unpaid_hours) { "0" }
  let!(:claim) do
    expense = create(:expense, company:, user: worker, currency: "INR", amount: "500.25", date: "2026-11-20",
      description: "Synthetic internet reimbursement")
    expense.approve!
    expense.update!(approved_at: Time.utc(2026, 11, 25, 12))
    expense
  end

  around { |example| travel_to(Time.utc(2026, 12, 5, 12)) { example.run } }

  before do
    ConsultantCompensation.create!(employment:, created_by: owner, effective_on: Date.new(2026, 11, 1), monthly_fee: 62_500,
      hours_per_day: 8, weekdays: [1, 2, 3, 4, 5], payment_source: "india", legal_entity_name: "Synthetic India Pvt Ltd",
      change_reason: "India accounts handoff")
    configure_synthetic_pto_policy
    record_synthetic_pto_treatment(unpaid_hours:)
    @revision = Payroll::ConsultantRevision.new(run, actor: accounts).create!(consultants: [{ employment_id: employment.id,
      confirmed_unpaid_hours: unpaid_hours, expense_ids: [claim.id], acknowledged: true }], cutoff: "2026-11-30",
      expected_digest: nil, idempotency_key: "synthetic-india-browser")
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: @revision.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: @revision.digest)
    browser = page.driver.browser.page
    browser.on("Runtime.consoleAPICalled") do |event|
      console_errors << event["args"].map { |arg| arg["value"] || arg["description"] }.join(" ") if event["type"] == "error"
    end
    browser.on("Runtime.exceptionThrown") { |event| console_errors << event.dig("exceptionDetails", "text") }
  end

  after { expect(console_errors).to eq([]) }

  it "keeps an eligible INR reimbursement selectable when preparing an INR revision" do
    sign_in accounts
    visit "/payroll/#{run.id}"

    within(find("[data-testid='preparation-consultant-#{employment.id}']", wait: 45)) do
      claim_label = find("label", text: claim.description)
      expect(claim_label).to have_text("INR 500.25")
      selection = claim_label.find("input[type='checkbox']:enabled")
      expect(selection).to be_checked
      selection.uncheck
      expect(selection).not_to be_checked
    end
  end

  it "lets an owner send the approved report and accounts record partial then full credit on desktop and mobile" do
    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("Synthetic internet reimbursement", wait: 15)
        expect(page).to have_text("INR 63,000.25")
        expect(page).to have_text("••••9012")
        expect(page).to have_text("Declared bank country IN", normalize_ws: true)
        expect(page).to have_text("Account currency INR", normalize_ws: true)
        expect(page).to have_text("Synthetic Branch")
        expect(page).to have_text("SYNTINBBXXX")
        expect(page).to have_no_text(bank_details.fetch("bank_account_number"))
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
        screenshot("owner-ready-desktop")
        click_button "Send approved report to accounts"
        expect(page).to have_text("Email queued")
        expect(page).to have_no_button("Send approved report to accounts")
      end
      handoff = PayrollIndiaHandoff.sole
      expect(handoff.entitlement_minor).to eq(6_300_025)
      Payroll::IndiaDelivery.new(handoff.payroll_india_deliveries.sole).deliver
      click_button "Refresh India handoffs"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("Sent to Accounts — Awaiting Payment")
        expect(page).to have_no_button("Record confirmed credit")
        screenshot("owner-awaiting-payment-desktop")
      end
      expect(claim.reload).to be_approved
      expect(claim.paid_at).to be_nil
      sign_out owner
      sign_in accounts
      page.driver.resize(390, 1000)
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("Sent to Accounts — Awaiting Payment", wait: 15)
        expect(page).to have_no_button("Send approved report to accounts")
        fill_in "Actual INR credit", with: "1000.00"
        fill_in "Credit date", with: "2026-12-06"
        fill_in "Bank transaction reference", with: "SYNTHETIC-INR-PART-1"
        click_button "Record confirmed credit"
        expect(page).to have_css("[role='alert']", text: "Enter a credit date within or after this payroll month and not in the future.")
        expect(handoff.payroll_india_credits.count).to eq(0)
        fill_in "Credit date", with: "2026-12-05"
        fill_in "Bank transaction reference", with: "SYNTHETIC-INR-PART-1"
        click_button "Record confirmed credit"
        expect(page).to have_text("Partially credited")
        expect(page).to have_text("Remaining: INR 62,000.25")
        expect(claim.reload).to be_approved
        screenshot("accounts-partial-mobile")
        fill_in "Actual INR credit", with: "62000.25"
        fill_in "Bank transaction reference", with: "SYNTHETIC-INR-PART-2"
        click_button "Record confirmed credit"
        expect(page).to have_css("div", text: "Credited", exact_text: true)
        expect(page).to have_text("Remaining: INR 0.00")
        find("summary", text: "Delivery and credit history").click
        expect(page).to have_text("Credit INR 1,000.00")
        expect(page).to have_text("Credit INR 62,000.25")
        expect(find("summary", text: "Delivery and credit history").evaluate_script("this.getBoundingClientRect().height")).to be >= 40
        screenshot("accounts-credited-mobile")
      end
      expect(handoff.reload.credited_minor).to eq(6_300_025)
      expect(claim.reload).to be_paid
      expect(claim.paid_at).to be_present
      expect(PayrollExpenseReservation.where(payroll_run: run, expense: claim).sole.settled_at).to be_present
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
    end
  end

  it "explains which Indian bank details to fix and disables sending an incomplete report" do
    employment.employee_record.update!(private_details: bank_details.except("bank_name"))
    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("Complete the account holder, bank name, country code, account currency, account number and IFSC in Employee records, then refresh.", wait: 15)
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
        expect(page).to have_button("Send approved report to accounts", disabled: true)
        expect(page).to have_no_text("SWIFT")
      end
    end
  end

  it "recovers a failed Razorpay list load and lets the owner recheck a changed unsent bank account" do
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    payout = PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      consultant_compensation: employment.consultant_compensations.find_by!(payment_source: "india"),
      prepared_by: owner, amount_minor: 6_300_025, bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012",
      idempotency_key: SecureRandom.uuid, source_context_digest: PayrollRazorpayPayout.source_digest(provider),
      validation_status: "active", name_match: "matched")
    employment.employee_record.update!(private_details: bank_details.merge("bank_account_number" => "123456780043"))
    failed_once = false
    allow_any_instance_of(Payroll::RazorpaySalary).to receive(:review).and_wrap_original do |review, **options|
      unless failed_once
        failed_once = true
        raise Payroll::Workflow::Conflict, "Temporary payout list failure"
      end
      review.call(**options)
    end
    client = instance_double(PaymentProviders::RazorpayClient)
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
    allow(client).to receive(:validate_bank_account).and_return({
      "id" => "fav_synthetic", "entity" => "fund_account.validation", "status" => "completed", "fund_account" => { "id" => "fa_synthetic" },
      "validation_results" => { "account_status" => "active", "registered_name" => worker.full_name }
    })

    sign_in owner
    page.driver.resize(390, 1000)
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      expect(page).to have_css("[aria-label='RazorpayX salary']")
      expect(page).to have_no_text("Loading Mercury payments…")
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_css("[role='alert']", text: "Temporary payout list failure")
        click_button "Retry loading payouts"
        expect(page).to have_text("••••9012")
        check_button = find_button("Check account", exact: true)
        page.scroll_to(check_button, align: :center)
        find_button("Check account", exact: true, disabled: false, obscured: false).click
        expect(page).to have_text("••••0043")
        expect(page).to have_no_button("Retry loading payouts")
        screenshot("razorpay-revalidated-mobile")
      end

      expect(payout.reload.released_at).to be_present
      PayrollRazorpayPayout.open.sole.update!(submitted_at: Time.current, submitted_by: owner)
      visit "/payroll/#{run.id}"
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_text("Awaiting payout confirmation")
        expect(page).to have_button("Check account", disabled: true)
        expect(page).to have_no_button("Resume in Test Mode")
      end
      expect(client).to have_received(:validate_bank_account).once
    end
  end

  it "lets an owner resume an unclaimed Razorpay payout and retry after rejected credentials or a refused connection" do
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    bank_holder = "Synthetic Legal Bank Holder"
    payout = PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      consultant_compensation: employment.consultant_compensations.find_by!(payment_source: "india"),
      prepared_by: owner, amount_minor: 6_300_025, bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012",
      idempotency_key: SecureRandom.uuid, source_context_digest: PayrollRazorpayPayout.source_digest(provider),
      validation_status: "active", name_match: "review", validated_fund_account_id: "fa_synthetic", registered_name: bank_holder)
    interrupted = false
    allow_any_instance_of(Payroll::RazorpaySalary).to receive(:dispatch_payout!).and_wrap_original do |dispatch, *args, **kwargs|
      unless interrupted
        interrupted = true
        raise Payroll::Workflow::Conflict, "Synthetic interruption before dispatch"
      end
      dispatch.call(*args, **kwargs)
    end
    client = instance_double(PaymentProviders::RazorpayClient)
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
    bank_reachable = true
    allow(client).to receive(:create_bank_payout).with(
      hash_including(reference_id: payout.idempotency_key, amount: payout.amount_minor), idempotency_key: payout.idempotency_key
    ) do
      expect_provider_change_to_be_blocked(provider, payout)
      if provider.reload.key_id == "rzp_live_synthetic"
        raise PaymentProviders::RazorpayClient::BankPayoutAuthenticationDeclined
      end
      raise PaymentProviders::RazorpayClient::NotSent unless bank_reachable

      {
        "id" => "pout_synthetic", "entity" => "payout", "status" => "processing", "currency" => "INR",
        "amount" => payout.amount_minor, "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic",
        "mode" => "NEFT", "purpose" => "salary"
      }
    end

    sign_in owner
    page.driver.resize(390, 1000)
    confirmation = ["Send ₹63000.25 via RazorpayX?", "Consultant #{worker.full_name}",
      "Bank registered name #{bank_holder}, account ••••9012"].join("\n")
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      expect(page).to have_css("[data-testid='preparation-consultant-#{employment.id}']", wait: 35)
      expect(page).to have_no_text("Loading Mercury payments…")
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_button("Pay with RazorpayX", disabled: true)
        click_button "Confirm registered name"
        expect(page).to have_button("Pay with RazorpayX", disabled: false)
        expect(payout.reload).to have_attributes(name_match: "matched", name_confirmed_by: owner)

        pay_button = find_button("Pay with RazorpayX", exact: true)
        page.scroll_to(pay_button, align: :center)
        dismiss_confirm(confirmation) do
          find_button("Pay with RazorpayX", exact: true, disabled: false, obscured: false).click
        end
        expect(razorpay_submit_requests(payout)).to be_empty
        expect(payout.reload).to have_attributes(dispatch_payload_digest: nil, submitted_at: nil)

        accept_confirm(confirmation) { click_button "Pay with RazorpayX" }
        expect(page).to have_text("Synthetic interruption before dispatch")
        expect(razorpay_submit_requests(payout).length).to eq(1)
        expect(payout.reload).to have_attributes(dispatch_payload_digest: be_present, submitted_at: nil)
        expect(client).not_to have_received(:create_bank_payout)

        accept_confirm(confirmation) { click_button "Pay with RazorpayX" }
        expect(page).to have_text("RazorpayX rejected the payout credentials. Update the API keys in Payment settings before trying again.")
        expect(payout.reload).to have_attributes(submitted_at: nil, failure_code: "razorpay_payout_authentication_declined")
        expect(client).to have_received(:create_bank_payout).once
        provider.update!(settings: provider.settings.merge("key_id" => "rzp_live_synthetic_rotated"))

        bank_reachable = false
        accept_confirm(confirmation) { click_button "Pay with RazorpayX" }
        expect(page).to have_text("The payout was not sent.")
        expect(page).to have_button("Pay with RazorpayX", disabled: false)
        expect(payout.reload).to have_attributes(submitted_at: nil, failure_code: "razorpay_payout_not_sent")
        screenshot("razorpay-connection-refused-mobile")

        bank_reachable = true
        accept_confirm(confirmation) { click_button "Pay with RazorpayX" }
        expect(page).to have_text("active · processing")
        expect(page).to have_button("Pay with RazorpayX", disabled: true)
        expect(razorpay_submit_requests(payout).length).to eq(4)
      end
    end

    expect(client).to have_received(:create_bank_payout).exactly(3).times
    expect(payout.reload).to have_attributes(razorpay_payout_id: "pout_synthetic", submitted_at: be_present)
  end

  it "resumes a committed pre-network payout in Test Mode only after the owner confirms" do
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("test")
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("MIRU_PAYROLL_RAZORPAY_ORIGINAL_ADMISSION_ENVIRONMENT", nil).and_return("test")
    create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    client = instance_double(PaymentProviders::RazorpayClient)
    allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
    allow(client).to receive(:validate_bank_account).and_return({
      "id" => "fav_synthetic", "entity" => "fund_account.validation", "status" => "completed", "fund_account" => { "id" => "fa_synthetic" },
      "validation_results" => { "account_status" => "active", "registered_name" => bank_details.fetch("bank_account_name") }
    })
    service = Payroll::RazorpaySalary.new(run)
    payout = service.validate!(actor: owner, employment_id: employment.id, expected_digest: @revision.digest)
    allow(service).to receive(:dispatch_with_current_provider).and_raise(Payroll::Workflow::Conflict, "Synthetic stop before admission")
    expect do
      service.submit!(actor: owner, payout_id: payout.id, expected_digest: @revision.digest)
    end.to raise_error(Payroll::Workflow::Conflict, "Synthetic stop before admission")
    expect(payout.reload).to have_attributes(original_dispatch_phase: "pre_network_v1", razorpay_payout_id: nil)
    allow(client).to receive(:create_bank_payout).with(
      hash_including(amount: payout.amount_minor, reference_id: payout.idempotency_key), idempotency_key: payout.idempotency_key
    ).and_return({ "id" => "pout_resumed", "status" => "processing", "currency" => "INR", "amount" => payout.amount_minor,
      "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_synthetic" })

    sign_in owner
    page.driver.resize(390, 1000)
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_text("Ready to resume in Test Mode", wait: 30)
        expect(page).to have_no_button("Match existing payout")
        confirmation = ["Resume the existing ₹63000.25 payout in RazorpayX Test Mode?", "Consultant #{worker.full_name}",
          "Bank registered name Synthetic Consultant, account ••••9012"].join("\n")
        page.scroll_to(find_button("Resume in Test Mode"), align: :center)
        dismiss_confirm(confirmation) { click_button "Resume in Test Mode" }
        expect(razorpay_submit_requests(payout)).to be_empty
        expect(client).not_to have_received(:create_bank_payout)

        accept_confirm(confirmation) { click_button "Resume in Test Mode" }
        expect(page).to have_text("active · processing")
        expect(page).to have_no_button("Resume in Test Mode")
        expect(razorpay_submit_requests(payout).size).to eq(1)
        screenshot("razorpay-original-admission-resumed-mobile")
      end
    end
    expect(client).to have_received(:create_bank_payout).once
    expect(payout.reload).to have_attributes(original_dispatch_phase: "network_possible_v1", razorpay_payout_id: "pout_resumed")
  end

  def razorpay_submit_requests(payout)
    razorpay_post_requests("#{payout.id}/submit")
  end

  def razorpay_post_requests(action)
    path = "/api/v1/payroll_runs/#{run.id}/razorpay_payouts/#{action}"
    page.driver.network_traffic(:all).select do |exchange|
      request = exchange.request
      request&.method == "POST" && URI.parse(request.url).path == path
    end
  end

  def expect_provider_change_to_be_blocked(provider, payout)
    claim, lock_held = Thread.new do
      PaymentsProvider.connection_pool.with_connection do
        claimed = PayrollRazorpayPayout.find(payout.id).submission_unknown?
        PaymentsProvider.transaction do
          PaymentsProvider.lock("FOR UPDATE NOWAIT").find(provider.id).update!(enabled: false)
        end
        [claimed, false]
      rescue ActiveRecord::LockWaitTimeout
        [claimed, true]
      end
    end.value
    expect(claim).to be(true)
    expect(lock_held).to be(true)
  end

  shared_examples "a reviewed Razorpay replacement after rejection" do
    around { |example| Capybara.using_wait_time(30) { example.run } }

    it "refreshes payroll after rejection and requires both reviewers before replacing the payout" do
      allow(ENV).to receive(:[]).with("MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT").and_return("live")
      provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
        settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
      original = PayrollPtoRecovery.heads.find_by(payroll_run: run, employment:)
      expect(original.present?).to eq(unpaid_hours != "0")
      reimbursement = PayrollExpenseReservation.active.find_by!(payroll_run: run, expense: claim)
      line = @revision.payroll_payload.fetch("lines").find { |entry| entry.fetch("employment_id") == employment.id }
      payout = PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
        consultant_compensation: employment.consultant_compensations.find_by!(payment_source: "india"),
        prepared_by: owner, submitted_by: owner, submitted_at: 1.hour.ago, amount_minor: line.dig("amounts", "net_minor"),
        bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012",
        idempotency_key: SecureRandom.uuid, source_context_digest: PayrollRazorpayPayout.source_digest(provider),
        validation_status: "active", name_match: "matched", validated_fund_account_id: "fa_original",
        payout_status: "pending", razorpay_payout_id: "pout_original")
      carried = approve_revision(payload: @revision.payroll_payload.deep_dup, parent: @revision.digest)
      client = instance_double(PaymentProviders::RazorpayClient)
      allow(PaymentProviders::RazorpayClient).to receive(:new).and_return(client)
      allow(client).to receive(:fetch_bank_payout).with("pout_original").and_return({
        "id" => "pout_original", "status" => "rejected", "currency" => "INR", "amount" => payout.amount_minor,
        "reference_id" => payout.idempotency_key, "fund_account_id" => "fa_original", "mode" => "NEFT", "purpose" => "salary"
      })
      allow(client).to receive(:validate_bank_account).and_return({
        "id" => "fav_replacement", "entity" => "fund_account.validation", "status" => "completed",
        "validation_results" => { "account_status" => "active", "registered_name" => "Synthetic Consultant" },
        "fund_account" => { "id" => "fa_replacement" }
      })
      allow(client).to receive(:create_bank_payout) do |payload, idempotency_key:|
        { "id" => "pout_replacement", "status" => "processing", "currency" => "INR", "amount" => payload.fetch(:amount),
          "reference_id" => idempotency_key, "fund_account_id" => "fa_replacement", "mode" => "NEFT", "purpose" => "salary" }
      end

      sign_in owner
      with_forgery_protection do
        visit "/payroll/#{run.id}"
        expect(page).to have_text("Existing transfer retained", wait: 35)
        within("[aria-label='RazorpayX salary']") do
          expect(page).to have_text("active · pending")
          click_button "Refresh"
          expect(page).to have_text("The assigned Accounts reviewer must save and approve a fresh revision")
          expect(page).to have_button("Check account", disabled: true)
          expect(page).to have_button("Pay with RazorpayX", disabled: true)
        end
        expect(page).to have_text("Existing transfer retained")
        click_button "Reload payroll review"
        within(find("[data-testid='preparation-consultant-#{employment.id}']", wait: 60)) do
          expect(page).to have_text("Can be included")
          expect(page).to have_no_text("Existing transfer retained")
        end
        expect(payout.reload).to have_attributes(payout_status: "rejected", released_at: nil)
        expect(run.reload.current_revision).to eq(carried)
        expect(reimbursement.reload).to have_attributes(payroll_revision: @revision, released_at: nil)
        expect(PayrollPtoRecovery.heads.find_by(payroll_run: run, employment:)).to eq(original)
        expect(client).not_to have_received(:validate_bank_account)
        expect(client).not_to have_received(:create_bank_payout)

        sign_out owner
        sign_in accounts
        visit "/payroll/#{run.id}"
        row = find("[data-testid='preparation-consultant-#{employment.id}']", wait: 60)
        within(row) do
          check "Include in this revision"
          find("label", text: "I reviewed:").find("input[type='checkbox']").check
        end
        control = find_button("Save revision for approval")
        page.scroll_to(control, align: :center)
        control.click
        expect(page).to have_text("Revision 3")
        expect(page).to have_no_text("Loading payroll review…")
        expect(page).to have_css("[aria-label='RazorpayX salary']", text: "active · rejected", wait: 60)
        page.scroll_to(find_button("Approve as accounts"), align: :center)
        page.evaluate_async_script <<~JS
          const done = arguments[0];
          requestAnimationFrame(() => requestAnimationFrame(() => done(true)));
        JS
        find_button("Approve as accounts", exact: true, disabled: false, obscured: false).click
        expect(page).to have_text("Accounts approved")
        expect(client).not_to have_received(:create_bank_payout)

        sign_out accounts
        sign_in owner
        visit "/payroll/#{run.id}"
        razorpay_panel = "[aria-label='RazorpayX salary']"
        within(find(razorpay_panel, text: "active · rejected", wait: 60)) do
          expect(page).to have_button("Check account", disabled: true)
          expect(page).to have_button("Pay with RazorpayX", disabled: true)
        end
        approve_button = find_button("Approve as owner and reserve claims", exact: true, disabled: false, wait: 60)
        approve_button.execute_script("this.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })")
        find_button("Approve as owner and reserve claims", exact: true, disabled: false, obscured: false, wait: 60).click
        expect(page).to have_text("Owner approved", wait: 60)
        within(find(razorpay_panel, wait: 60)) do
          control = find_button("Check account", exact: true, disabled: false, wait: 60)
          control.execute_script("this.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' })")
          find_button("Check account", exact: true, disabled: false, obscured: false, wait: 60).click
          validation_statuses = -> { razorpay_post_requests("validate_account").map { |exchange| exchange.response&.status || :pending } }
          expect(page).to have_text("active · unsent"), -> {
            "Expected an active, unsent payout after Check account; validation POST responses: #{validation_statuses.call.inspect}"
          }
          expect(validation_statuses.call).to eq([200])
          expect(client).to have_received(:validate_bank_account).once
          expect(client).not_to have_received(:create_bank_payout)
          accept_confirm(/Send .* via RazorpayX/) { click_button "Pay with RazorpayX" }
          expect(page).to have_text("active · processing")
        end
      end

      fresh = run.reload.current_revision
      expect(reimbursement.reload.released_at).to be_present
      expect(PayrollExpenseReservation.active.find_by!(payroll_run: run, expense: claim).payroll_revision).to eq(fresh)
      if original
        recovery = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
        expect(recovery).to have_attributes(payroll_revision_id: fresh.id, kind: "reserved", amount_minor: original.amount_minor)
        expect(recovery.previous_recovery).to have_attributes(kind: "released", previous_recovery_id: original.id)
      end
      expect(fresh.payroll_approvals.pluck(:stage)).to match_array(%w[accounts final])
      expect(payout.reload).to have_attributes(payroll_revision_id: @revision.id, razorpay_payout_id: "pout_original", released_at: be_present)
      replacement = PayrollRazorpayPayout.open.find_by!(payroll_run: run, employment:)
      expect(replacement).to have_attributes(payroll_revision_id: fresh.id, amount_minor: payout.amount_minor, razorpay_payout_id: "pout_replacement")
      expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
      expect(client).to have_received(:create_bank_payout).once
    end
  end

  context "with retained reimbursement and PTO reservations" do
    let(:unpaid_hours) { "1" }

    it_behaves_like "a reviewed Razorpay replacement after rejection"
  end

  context "with only a retained reimbursement reservation" do
    it_behaves_like "a reviewed Razorpay replacement after rejection"
  end

  it "refreshes a reversed payout after the configured Razorpay funding account changes" do
    original_account = "123456789"
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_test_synthetic", key_secret: "synthetic", payout_account_number: original_account })
    payout = PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      consultant_compensation: employment.consultant_compensations.find_by!(payment_source: "india"),
      prepared_by: owner, submitted_by: owner, submitted_at: 30.minutes.ago, settled_at: 10.minutes.ago,
      amount_minor: 6_300_025, bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012",
      idempotency_key: SecureRandom.uuid, razorpay_payout_id: "pout_synthetic", validated_fund_account_id: "fa_synthetic",
      source_context_digest: PayrollRazorpayPayout.source_digest(provider), validation_status: "active", name_match: "matched",
      payout_status: "processed")
    provider.update!(settings: provider.settings.merge("payout_account_number" => "123456780"))

    readback = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_synthetic").to_return(
      status: 200, headers: { "Content-Type" => "application/json" }, body: {
        id: payout.razorpay_payout_id, entity: "payout", status: "reversed", currency: "INR", amount: payout.amount_minor,
        reference_id: payout.idempotency_key, fund_account_id: payout.validated_fund_account_id, mode: "NEFT", purpose: "salary",
        debit_account_number: original_account
      }.to_json
    )

    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_text("active · processed")
        click_button "Refresh"
        expect(page).to have_text("The bank reversed this payout.")
        expect(page).to have_button("Pay with RazorpayX", disabled: true)
        expect(page).to have_no_text(original_account)
      end
    end

    expect(readback).to have_been_requested.once
    expect(payout.reload).to have_attributes(payout_status: "reversed", released_at: nil)
  end

  it "lets assigned Accounts confirm a processed Razorpay payout from actual bank credit" do
    provider = create(:payments_provider, company:, name: PaymentsProvider::RAZORPAY_PROVIDER, enabled: true, connected: true,
      settings: { key_id: "rzp_live_synthetic", key_secret: "synthetic", payout_account_number: "123456789" })
    payout = PayrollRazorpayPayout.create!(company:, payroll_run: run, payroll_revision: @revision, employment:,
      consultant_compensation: employment.consultant_compensations.find_by!(payment_source: "india"),
      prepared_by: owner, submitted_by: owner, submitted_at: 30.minutes.ago, settled_at: 10.minutes.ago,
      amount_minor: 6_300_025, bank_details_digest: synthetic_india_bank_digest, account_mask: "••••9012",
      idempotency_key: SecureRandom.uuid, razorpay_payout_id: "pout_synthetic", validated_fund_account_id: "fa_synthetic",
      source_context_digest: PayrollRazorpayPayout.source_digest(provider), validation_status: "active", name_match: "matched",
      payout_status: "processed")
    reference = "SYNTHETIC-NEFT-CREDIT-001"
    reservation = PayrollExpenseReservation.active.find_by!(expense: claim)
    reservation.update!(released_at: Time.current)

    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_text("Waiting for Accounts to confirm beneficiary credit.")
        expect(page).to have_no_button("Record confirmed credit")
        screenshot("razorpay-awaiting-credit-desktop")
      end
      expect(claim.reload).to be_approved

      sign_in accounts
      page.driver.resize(390, 1000)
      visit "/payroll/#{run.id}"
      within("[aria-label='RazorpayX salary']") do
        expect(page).to have_no_button("Pay with RazorpayX")
        fill_in "Actual INR credit", with: "63000.25"
        fill_in "Credit date", with: "2026-12-05"
        fill_in "Bank transaction reference", with: reference
        click_button "Record confirmed credit"
        expect(page).to have_css("[role='status']", text: "Bank credit recorded")
        expect(page).to have_field("Actual INR credit", with: "63000.25")
        expect(page).to have_field("Credit date", with: "2026-12-05")
        expect(page).to have_field("Bank transaction reference", with: reference)
        expect(claim.reload).to be_approved

        reservation.update!(released_at: nil)
        click_button "Record confirmed credit"
        expect(page).to have_css("[role='status']", text: "Beneficiary credit confirmed and payroll items settled.")
        expect(page).to have_no_text(reference)
        expect(page).to have_no_button("Record confirmed credit")
        screenshot("razorpay-confirmed-credit-mobile")
        click_button "View NEFT documents"
        within("[aria-label='Domestic NEFT documents']") do
          expect(page).to have_select("Bank document type", options: ["NEFT bank credit advice"])
          attach_file "Bank-issued file", Rails.root.join("spec/support/fixtures/pdf-file.pdf")
          fill_in "Document note / correction reason", with: "Synthetic beneficiary bank confirmation"
          click_button "Save bank document"
          expect(page).to have_css("button", text: "Download NEFT bank credit advice")
          expect(page).to have_text("Synthetic beneficiary bank confirmation")
          screenshot("razorpay-neft-advice-mobile")
          document = PayrollRemittanceDocument.where(payroll_razorpay_payout_id: payout.id).sole
          Dir.mktmpdir("synthetic-neft-advice-download") do |directory|
            downloads = page.driver.browser.downloads
            downloads.set_behavior(save_path: directory)
            expect(downloads.wait(10) { click_button "Download NEFT bank credit advice ##{document.id}" }).to be(true)
            expect(Digest::SHA256.file(Dir[File.join(directory, "*.pdf")].sole).hexdigest).to eq(document.details.dig("file", "sha256"))
          end
        end
      end
      expect(PayrollIndiaCredit.where(payroll_razorpay_payout_id: payout.id).sole.actor).to eq(accounts)
      expect(PayrollRemittanceDocument.where(payroll_razorpay_payout_id: payout.id).sole.document_kind).to eq("neft_credit_advice")
      expect(claim.reload).to be_paid
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      expect(a_request(:any, /razorpay/)).not_to have_been_made
    end
  end

  it "lets accounts resolve an unknown email before the owner retries just the unsent attempt" do
    handoff = Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id,
      expected_digest: @revision.digest, accounts_email: mailbox, bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    handoff.payroll_india_deliveries.sole.update!(state: "uncertain", started_at: 20.minutes.ago)
    sign_in accounts
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("Delivery uncertain — review required", wait: 15)
        expect(page).to have_no_button("Retry unsent email")
        select "Confirmed not delivered", from: "Verified delivery outcome"
        fill_in "Provider or mailbox evidence reference", with: "Synthetic provider review 123"
        check "I confirmed the previous delivery worker has stopped."
        click_button "Record delivery review"
        expect(page).to have_text("Email not sent")
      end
      sign_out accounts
      sign_in owner
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        click_button "Retry unsent email"
        expect(page).to have_text("Email queued")
      end
      expect(handoff.payroll_india_deliveries.order(:attempt_number).pluck(:state)).to eq(%w[failed queued])
      expect(handoff.reload.credited_minor).to eq(0)
      expect(claim.reload.paid_at).to be_nil
    end
  end

  it "refreshes the payroll revision and totals before confirming a newly approved report" do
    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      expect_payroll_fact("Current revision", "#{@revision.number} · #{@revision.digest.first(12)}")
      expect_payroll_fact("Recorded net payroll total", "INR 63,000.25")
      within("[aria-label='India accounts payments']") do
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
      end

      click_button "Refresh India handoffs"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_field("Accounts recipient email", with: "")
        expect(page).to have_unchecked_field("I verified the beneficiary and recipient mailbox.")
        expect(page).to have_button("Send approved report to accounts", disabled: true)
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
      end
      expect_payroll_fact("Current revision", "#{@revision.number} · #{@revision.digest.first(12)}")
      expect(run.reload.current_revision.digest).to eq(@revision.digest)
      expect(PayrollIndiaHandoff.count).to eq(0)
      expect(PayrollIndiaDelivery.count).to eq(0)

      fresh_revision = approve_revision(parent: @revision.digest)
      expect(fresh_revision.digest).not_to eq(@revision.digest)
      click_button "Refresh India handoffs"

      expect_payroll_fact("Current revision", "#{fresh_revision.number} · #{fresh_revision.digest.first(12)}")
      expect_payroll_fact("Calculation revision", fresh_revision.digest.first(12))
      expect_payroll_fact("Recorded net payroll total", "INR 62,500.00")
      expect_payroll_fact("Calculated net total", "INR 62,500.00")
      expect(page).to have_css("p", text: "#{company.name} · Owner approved", exact_text: true)
      within("[aria-label='India accounts payments']") do
        expect(page).to have_no_css("[role='alert']")
        expect(page).to have_unchecked_field("I verified the beneficiary and recipient mailbox.")
        expect(page).to have_field("Accounts recipient email", with: "")
        expect(page).to have_button("Send approved report to accounts", disabled: true)
        screenshot("owner-refreshed-payroll-desktop")
      end
    end
  end

  it "requires a new owner confirmation when bank details change after the displayed preview" do
    fail_next_load = false
    fail_next_response = false
    handoff_statuses = []
    allow_any_instance_of(Api::V1::PayrollIndiaHandoffsController).to receive(:render).and_wrap_original do |original, *arguments, **options|
      if original.receiver.action_name == "create" && fail_next_response
        fail_next_response = false
        options = options.merge(json: { errors: "Synthetic India handoff response failed" }, status: 503)
      end
      result = original.call(*arguments, **options)
      handoff_statuses << original.receiver.response.status if original.receiver.action_name == "create"
      result
    end
    allow_any_instance_of(Api::V1::PayrollIndiaHandoffsController).to receive(:index).and_wrap_original do |original, *arguments|
      if fail_next_load
        fail_next_load = false
        original.receiver.render json: { errors: "Synthetic India handoff refresh failed" }, status: 503
      else
        original.call(*arguments)
      end
    end
    sign_in owner
    with_forgery_protection do
      visit "/payroll/#{run.id}"
      within("[aria-label='India accounts payments']") do
        expect(page).to have_text("••••9012", wait: 15)
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
        employment.employee_record.update!(private_details: bank_details.merge("bank_account_number" => "999999998888"))
        click_button "Send approved report to accounts"
        expect(page).to have_text("••••8888")
        expect(handoff_statuses).to eq([409])
        expect(PayrollIndiaHandoff.count).to eq(0)
        expect(PayrollIndiaDelivery.count).to eq(0)
        expect(page).to have_unchecked_field("I verified the beneficiary and recipient mailbox.")
        expect(page).to have_field("Accounts recipient email", with: "")
        expect(page).to have_button("Send approved report to accounts", disabled: true)
        expect(page).to have_css("[role='alert']", text: "Bank details changed; reload and verify the beneficiary again")
        screenshot("owner-bank-reconfirmation-desktop")
        fill_in "Accounts recipient email", with: mailbox
        check "I verified the beneficiary and recipient mailbox."
        fail_next_response = true
        fail_next_load = true
        click_button "Send approved report to accounts"
        expect(page).to have_css("[role='alert']", text: "Synthetic India handoff refresh failed")
        expect(page).to have_css("[role='alert']", text: "Synthetic India handoff response failed")
        expect(handoff_statuses).to eq([409, 503])
        expect(PayrollIndiaHandoff.count).to eq(1)
        expect(PayrollIndiaDelivery.count).to eq(1)
        expect(page).to have_field("Accounts recipient email", with: mailbox)
        expect(page).to have_checked_field("I verified the beneficiary and recipient mailbox.")
        expect do
          click_button "Send approved report to accounts"
          expect(page).to have_text("Email queued")
        end.not_to have_enqueued_job
        expect(page).to have_no_css("[role='alert']")
        expect(handoff_statuses).to eq([409, 503, 201])
        expect(PayrollIndiaHandoff.count).to eq(1)
        expect(PayrollIndiaDelivery.count).to eq(1)
      end
      expect(PayrollIndiaHandoff.sole.report.dig("bank_details", "bank_account_number")).to eq("999999998888")
    end
  end

  it "renders the actual confidential email clearly at desktop and mobile widths" do
    handoff = Payroll::IndiaHandoff.new(run).create!(actor: owner, employment_id: employment.id,
      expected_digest: @revision.digest, accounts_email: mailbox, bank_confirmed: true, expected_bank_digest: synthetic_india_bank_digest)
    html = PayrollIndiaMailer.report(handoff.payroll_india_deliveries.sole.id).message.html_part.body.decoded
    [1400, 390].each do |width|
      page.driver.resize(width, 1000)
      visit "data:text/html;base64,#{Base64.strict_encode64(html)}"
      expect(page).to have_text("Confidential India payroll report")
      expect(page).to have_text("Synthetic internet reimbursement")
      expect(page).to have_text(bank_details.fetch("bank_account_number"))
      expect(page).to have_text("63,000.25")
      expect(page).to have_no_text("bank_digest")
      expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")).to be(true)
      screenshot("confidential-email-#{width}")
    end
  end

  def expect_payroll_fact(label, value)
    expect(find("dt", exact_text: label).find(:xpath, "..").find("dd")).to have_text(value, exact: true)
  end

  def screenshot(name)
    return if ENV["INDIA_PAYROLL_SHOTS"].blank?

    directory = File.expand_path(ENV["INDIA_PAYROLL_SHOTS"], Rails.root)
    FileUtils.mkdir_p(directory)
    page.save_screenshot(File.join(directory, "#{name}.png"), full: true)
  end
end
