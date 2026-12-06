# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryUsdPayment do
  before(:example, :committed_ach_profile) do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  include_context "approved mercury USD consultant payroll"
  let(:service) { described_class.new(run) }

  it "requires independent live ACH activation when the shared Mercury switch already enables live wires" do
    source = PayrollMercuryConnection.find_by!(company_id: company.id)
    allow(source).to receive(:environment).and_return("live")
    allow(service).to receive(:connection).and_return(source)
    allow(Payroll::MercuryWrites).to receive(:enabled?).with(company.id, "live").and_return(true)
    switch = described_class::LIVE_WRITES_SWITCH
    allow(ENV).to receive(:[]).with(switch).and_return(nil)
    expect(service.review).to include(writes_enabled: false)

    allow(ENV).to receive(:[]).with(switch).and_return("1")
    expect(service.review).to include(writes_enabled: true)
  end

  it "queues an ACH approval without a wire purpose or fee, then settles when the transaction is sent" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_mercury_write(mercury_json(request))

    service.submit!(actor: owner, payout_id: payout.id)
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").with { |posted|
      body = JSON.parse(posted.body)
      body["paymentMethod"] == "ach" && body["amount"] == 5_000 && !body.key?("chargeType") && !body.key?("purpose") &&
        body["idempotencyKey"] == payout.idempotency_key
    }).to have_been_made.once
    expect(payout.reload.payout_status).to eq("pending_approval")

    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -5_000)] }))
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "sent", request_status: "approved", transaction_status: "sent")
    expect(payout.settled_at).to be_present

    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
  end

  it "retains a sent payout when transaction refresh fails and records a subsequent reversal" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    request_url = "#{mercury_base}/request-send-money/#{request_id}"
    transaction_url = %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}
    stub_request(:get, request_url).to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -5_000)] }))
    settled_at = service.refresh!(actor: owner, payout_id: payout.id).settled_at

    stub_request(:get, transaction_url).to_timeout
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict)
    expect(payout.reload).to have_attributes(payout_status: "sent", transaction_status: "sent", settled_at:)
    expect(payout).to be_settled

    stub_request(:get, request_url).to_return(mercury_json(request))
    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "reversed", "amount" => -5_000)] }))
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "reversed", request_status: "pendingApproval",
      transaction_status: "reversed", settled_at:)
    expect(payout).not_to be_settled
    expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_relink")).to be(false)
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("payout_in_progress") }
  end

  it "blocks new compensation terms until an open USD payout is explicitly released" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    terms = payout.consultant_compensation.dup
    terms.change_reason = "Revised synthetic fee"

    expect(terms.save).to be(false)
    expect(terms.errors[:effective_on]).to include("falls in a month with bank activity or an India handoff; start the new terms in a later month")

    payout.update!(submitted_by: owner, submitted_at: Time.current)
    expect(terms.save).to be(false)

    payout.update!(payout_status: "rejected", provider_request_id: request_id)
    expect(terms.save).to be(false)

    payout.update!(released_at: Time.current)
    expect(terms.save).to be(true)
  end

  it "commits the ACH claim before submitting so an overlapping call cannot send again", :committed_ach_profile do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    endpoint = "#{mercury_base}/account/#{account_id}/request-send-money"
    request = stub_request(:post, endpoint).to_return do
      expect(ApplicationRecord.connection.transaction_open?).to be(false)
      expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: Time.current, provider_request_id: nil)
      expect { described_class.new(PayrollRun.find(run.id)).submit!(actor: owner, payout_id: payout.id) }
        .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["submission_uncertain"]) }
      mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000))
    end

    expect(service.submit!(actor: owner, payout_id: payout.id)).to have_attributes(
      submitted_by: owner, submitted_at: Time.current, provider_request_id: request_id, payout_status: "pending_approval")
    expect(request).to have_been_requested.once
  end

  it "refuses to claim an ACH payout when a concurrent bank profile edit commits first", :committed_ach_profile do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = stub_mercury_write(mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000)))
    backend = Queue.new
    submission = nil
    blocked_by_edit = false

    employment.with_lock do
      employment.employee_record.update!(private_details: us_bank.merge("bank_routing_number" => "011000015"))
      submission = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          backend << connection.select_value("SELECT pg_backend_pid()")
          described_class.new(PayrollRun.find(run.id)).submit!(actor: owner, payout_id: payout.id)
          :submitted
        rescue Payroll::MercuryPayment::Blocked => error
          error.codes
        end
      end
      pid = Timeout.timeout(5) { backend.pop }
      Timeout.timeout(5) do
        loop do
          blocked_by_edit = ApplicationRecord.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{Integer(pid)}))")
          break if blocked_by_edit || submission.join(0.01)
        end
      end
    end

    expect(submission.value).to eq(["bank_details_changed"])
    expect(blocked_by_edit).to be(true)
    expect(payout.reload).to have_attributes(submitted_at: nil, provider_request_id: nil)
    expect(request).not_to have_been_requested
  ensure
    submission&.join(5)
  end

  it "keeps the original approved payout on hold after a transport timeout" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_timeout

    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict, /Confirm the request in Mercury/)
    expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: Time.current, provider_request_id: nil, released_at: nil)
    expect(service.review.fetch(:lines).first.dig("payout", "payout_status")).to eq("submission_uncertain")
    expect { service.submit!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["submission_uncertain"]) }
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_in_progress"]) }
    expect(request).to have_been_requested.once
  end

  it "links an unconfirmed payout to the original marked Mercury request without submitting again" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    marker = nil
    post = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do |request|
      marker = JSON.parse(request.body).fetch("note")
      raise Net::ReadTimeout
    end
    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict)
    expect(marker).to match(/\Aach-[a-f0-9]{32}\z/)
    original_submission = payout.reload.submitted_at
    get = stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(
      mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => marker, "status" => "approved")))

    expect { service.reconcile!(actor: accounts, payout_id: payout.id, request_id:) }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect(get).not_to have_been_requested

    expect(service.reconcile!(actor: owner, payout_id: payout.id, request_id:)).to have_attributes(
      submitted_by: owner, submitted_at: original_submission, provider_request_id: request_id, payout_status: "approved")
    expect(get).to have_been_requested.once
    expect(post).to have_been_requested.once
  end

  it "keeps the hold when the Mercury lookup lacks the exact marker, identity, or open status" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    endpoint = "#{mercury_base}/request-send-money/#{request_id}"

    [{ "memo" => nil }, { "memo" => "ach-#{SecureRandom.hex(16)}" }, { "requestId" => SecureRandom.uuid },
      { "status" => "rejected" }].each do |different|
      stub_request(:get, endpoint).to_return(mercury_json(request.merge(different)))
      expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id:) }.to raise_error(Payroll::MercuryPayment::Blocked)
      expect(payout.reload).to be_submission_unconfirmed
    end
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end

  it "preserves a recovery that finishes while the original POST is waiting for its response" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request.merge("status" => "approved")))
    post = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do
      described_class.new(PayrollRun.find(run.id)).reconcile!(actor: owner, payout_id: payout.id, request_id:)
      mercury_json(request)
    end

    expect(service.submit!(actor: owner, payout_id: payout.id)).to have_attributes(
      provider_request_id: request_id, payout_status: "approved", request_status: "approved")
    expect(post).to have_been_requested.once
  end

  it "keeps a recovered payout under review when the late POST names a different request" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key, "status" => "approved")
    get = stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))
    stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do
      described_class.new(PayrollRun.find(run.id)).reconcile!(actor: owner, payout_id: payout.id, request_id:)
      mercury_json(request.merge("requestId" => SecureRandom.uuid))
    end

    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect(payout.reload).to have_attributes(provider_request_id: request_id, failure_reason: "provider_request_conflict")
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect(get).to have_been_requested.once
  end

  it "keeps an approved payout unsettled when Mercury returns only part of the transaction list" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "status" => "approved")
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 2, "transactions" => [mercury_transaction("status" => "sent", "amount" => -5_000)] }))

    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "approved", settled_at: nil)
  end

  it "does not make an approved payout replaceable when a later approval lookup reports it cancelled" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "status" => "approved")
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request.merge("status" => "cancelled")))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 0, "transactions" => [] }))

    expect(service.refresh!(actor: owner, payout_id: payout.id)).to have_attributes(
      request_status: "cancelled", payout_status: "approved", released_at: nil)
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("payout_in_progress") }
  end

  it "refuses a Mercury recipient whose routing number does not match the profile" do
    approve_usd_revision
    stub_ach_recipient("011000015")
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["recipient_mismatch"]) }
  end

  it "refuses to send when Mercury changes the linked recipient's routing without changing its ID" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    stub_ach_recipient("011000015")

    expect { service.submit!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["recipient_mismatch"]) }
    expect(payout.reload).to have_attributes(submitted_at: nil, provider_request_id: nil)
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end

  it "refuses to link a recipient when the bank profile changes during the lookup" do
    approve_usd_revision
    lookup = stub_request(:get, "#{mercury_base}/recipient/#{recipient_id}").to_return do
      EmployeeRecord.find(employment.employee_record.id).update!(private_details: us_bank.merge("bank_routing_number" => "011000015"))
      mercury_json(ach_recipient)
    end

    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["recipient_mismatch"]) }
    expect(lookup).to have_been_requested.once
    expect(PayrollMercuryUsdPayout.where(payroll_run: run, employment:)).to be_empty
  end

  it "lets the owner replace a newly linked payout that was never submitted after the bank profile changes" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    employment.employee_record.update!(private_details: us_bank.merge("bank_routing_number" => "011000015"))
    stub_ach_recipient("011000015")

    expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_relink")).to be(true)
    replacement = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    expect(replacement.id).not_to eq(payout.id)
    expect(payout.reload).to have_attributes(released_at: be_present, submitted_at: nil)
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end

  it "keeps a legacy claim on hold when it lacks the outbound recovery marker" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(idempotency_key: SecureRandom.uuid, submitted_by: owner, submitted_at: Time.current)

    expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_reconcile")).to be(false)
    expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("mercury_recovery_unavailable") }
    expect(a_request(:get, "#{mercury_base}/request-send-money/#{request_id}")).not_to have_been_made
    expect(payout.reload).to be_submission_unconfirmed
  end

  it "prevents the same provider approval request from binding to a second payout" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    stub_mercury_write(mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000)))
    service.submit!(actor: owner, payout_id: payout.id)
    other_run = PayrollRun.create!(company:, period: run.period - 1.month, currency: "USD",
      accounts_reviewer: accounts, final_reviewer: owner)
    duplicate = payout.reload.dup
    duplicate.assign_attributes(payroll_run: other_run, idempotency_key: SecureRandom.uuid)

    expect { PayrollMercuryUsdPayout.transaction(requires_new: true) { duplicate.save! } }
      .to raise_error(ActiveRecord::RecordNotUnique, /index_mercury_usd_payouts_on_unique_request/)
  end
end
