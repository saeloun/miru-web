# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mercury ACH correction API", type: :request do
  before(:example, :committed_ach_phase_api) do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  after(:example, :committed_ach_phase_api) do
    DatabaseCleaner.clean_with(:truncation, except: %w[ar_internal_metadata schema_migrations])
  end

  include_context "approved mercury USD consultant payroll"

  it "lets only an owner release an unsubmitted recipient binding and link a different recipient without changing the bank profile", :ach_release do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    stub_ach_recipient
    payment = Payroll::MercuryUsdPayment.new(run)
    payout = payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    original = payout.attributes.except("released_at", "updated_at")
    release_path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments/#{payout.id}/release"
    payments_path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments"
    WebMock.reset_executed_requests!

    sign_in accounts
    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(403)
    get payments_path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_release")).to be(false)

    sign_in owner
    get payments_path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_release")).to be(true)
    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(200)
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout")).to be_nil
    expect(payout.reload.released_at).to be_present
    expect(payout.attributes.except("released_at", "updated_at")).to eq(original)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made

    post release_path, params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(422)
    expect(json_response.fetch("codes")).to eq(["payout_not_releasable"])

    replacement_id = SecureRandom.uuid
    stub_request(:get, "#{mercury_base}/recipient/#{replacement_id}").to_return(mercury_json(ach_recipient.merge("id" => replacement_id)))
    post payments_path, params: { company_id: company.id, employment_id: employment.id, recipient_id: replacement_id }, as: :json
    expect(response).to have_http_status(201)
    replacement = PayrollMercuryUsdPayout.open.sole
    expect(replacement).to have_attributes(payroll_revision: revision, mercury_recipient_id: replacement_id, bank_details_digest: payout.bank_details_digest)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "scopes verification of a rejected request to the run and its active workspace owner" do
    allow(ENV).to receive(:[]).with(Payroll::MercuryUsdPayment::PRE_NETWORK_SWITCH).and_return(nil)
    approve_usd_revision
    stub_ach_recipient
    payment = Payroll::MercuryUsdPayment.new(run)
    payout = payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    stub_mercury_write(mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000, "status" => "rejected")))
    payment.submit!(actor: owner, payout_id: payout.id)
    allow(ENV).to receive(:[]).with(Payroll::MercuryUsdPayment::PRE_NETWORK_SWITCH).and_return("1")
    path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments"
    other_run = PayrollRun.create!(company:, period: Date.new(2026, 12, 1), currency: "USD", accounts_reviewer: accounts,
      final_reviewer: owner)
    WebMock.reset_executed_requests!

    sign_in accounts
    get path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_verify_rejection")).to be(false)
    post "#{path}/#{payout.id}/release_rejected", params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(403)

    sign_in owner
    get path, as: :json
    expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_verify_rejection")).to be(true)
    post "#{path}/#{payout.id}/release_rejected", params: { company_id: create(:company).id }, as: :json
    expect(response).to have_http_status(409)
    post "/api/v1/payroll_runs/#{other_run.id}/mercury_usd_payments/#{payout.id}/release_rejected",
      params: { company_id: company.id }, as: :json
    expect(response).to have_http_status(404)
    expect(payout.reload.released_at).to be_nil
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "hides and rejects the verified rejection release when the sandbox pilot is disabled" do
    allow(ENV).to receive(:[]).with(Payroll::MercuryUsdPayment::PRE_NETWORK_SWITCH).and_return(nil)
    approve_usd_revision
    stub_ach_recipient
    payment = Payroll::MercuryUsdPayment.new(run)
    payout = payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    rejected = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key, "status" => "rejected",
      "reviews" => [{ "reviewedAt" => 2.seconds.from_now.utc.iso8601, "reviewerUserId" => SecureRandom.uuid, "status" => "rejected" }])
    stub_mercury_write(mercury_json(rejected))
    payment.submit!(actor: owner, payout_id: payout.id)
    expect(payout.reload).to have_attributes(payout_status: "rejected", provider_request_id: request_id, released_at: nil)
    path = "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments"
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(rejected))
    stub_request(:get, "#{mercury_base}/account/#{account_id}/transactions").with(query: hash_including("requestId" => request_id))
      .to_return(mercury_json({ "total" => 0, "transactions" => [] }))
    WebMock.reset_executed_requests!

    sign_in owner
    get path, as: :json
    expect(response).to have_http_status(200)
    can_verify = json_response.dig("mercury_usd_payments", "lines", 0, "payout", "can_verify_rejection")
    post "#{path}/#{payout.id}/release_rejected", params: { company_id: company.id }, as: :json

    expect(can_verify).to be(false)
    expect(response).to have_http_status(422)
    expect(json_response.fetch("codes")).to eq(["mercury_rejection_unverified"])
    expect(payout.reload).to have_attributes(payout_status: "rejected", provider_request_id: request_id, released_at: nil)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  context "with the pre-network recovery API", :committed_ach_phase_api do
    self.use_transactional_tests = false
    let(:pilot) { Payroll::MercuryUsdPayment::PRE_NETWORK_SWITCH }
    let(:payment) { Payroll::MercuryUsdPayment.new(run) }
    let(:payout) do
      approve_usd_revision
      stub_ach_recipient
      payment.link!(actor: owner, employment_id: employment.id, recipient_id:)
    end
    let(:payments_path) { "/api/v1/payroll_runs/#{run.id}/mercury_usd_payments" }
    let(:verify_path) { "#{payments_path}/#{payout.id}/verify_undispatched" }
    let(:resume_path) { "#{payments_path}/#{payout.id}/resume_original" }

    before { allow(ENV).to receive(:[]).with(pilot).and_return("1") }

    def prepare_before_wire
      allow(payment).to receive(:admit_wire!).and_raise(SignalException.new("TERM"))
      expect { payment.submit!(actor: owner, payout_id: payout.id) }.to raise_error(SignalException)
      WebMock.reset_executed_requests!
    end

    def verify_token
      post verify_path, params: { company_id: company.id.to_s }, as: :json
      expect(response).to have_http_status(200)
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
      expect(json_response.keys).to eq(["resume_token"])
      json_response.fetch("resume_token")
    end

    def reviewed_payout
      get payments_path, as: :json
      expect(response).to have_http_status(200)
      json_response.dig("mercury_usd_payments", "lines", 0, "payout")
    end

    it "verifies locally, filters the resume token in instrumentation, and sends the original payout once" do
      prepare_before_wire
      original = payout.reload.attributes.slice("idempotency_key", "submitted_at", "submitted_by_id")
      sign_in owner
      listing = reviewed_payout
      expect(listing).to include("payout_status" => "held_before_sending", "can_verify_undispatched" => true, "can_reconcile" => false)
      expect(listing.keys & %w[resume_token dispatch_phase dispatch_fingerprint]).to be_empty
      token = verify_token
      expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made

      sent = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do |posted|
        expect(JSON.parse(posted.body)).to include("idempotencyKey" => original.fetch("idempotency_key"),
          "note" => original.fetch("idempotency_key"), "recipientId" => recipient_id, "amount" => 5_000)
        mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000))
      end
      token_was_filtered = []
      subscriber = lambda do |*event|
        payload = event.last
        token_was_filtered << (payload.fetch(:params)["resume_token"] == "[FILTERED]") if payload[:action] == "resume_original"
      end
      ActiveSupport::Notifications.subscribed(subscriber, "process_action.action_controller") do
        post resume_path, params: { company_id: company.id, resume_token: token }, as: :json
      end
      expect(response).to have_http_status(200)
      expect(token_was_filtered).to eq([true])
      expect(json_response).to include("payout_id" => payout.id.to_s)
      expect(json_response.dig("mercury_usd_payments", "lines", 0, "payout")).to include(
        "id" => payout.id, "provider_request_id" => request_id, "can_verify_undispatched" => false)
      expect(json_response.keys).not_to include("resume_token")

      post resume_path, params: { company_id: company.id, resume_token: token }, as: :json
      expect(response).to have_http_status(409)
      expect(json_response.fetch("codes")).to eq(["pre_network_dispatch_unavailable"])
      expect(payout.reload.attributes).to include(original.merge("provider_request_id" => request_id, "released_at" => nil))
      expect(sent).to have_been_requested.once
    end

    it "describes a known undispatched hold when verification is unavailable and refuses either provider lookup", :aggregate_failures do
      prepare_before_wire
      allow(ENV).to receive(:[]).with(pilot).and_return(nil)
      sign_in owner
      reconcile_path = "#{payments_path}/#{payout.id}/reconcile"
      lookup = stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(status: 404)
      discovery = stub_request(:get, "#{mercury_base}/request-send-money").with(query: hash_including("accountId" => account_id))
        .to_return(status: 404)

      expect(reviewed_payout).to include("payout_status" => "held_before_sending", "can_verify_undispatched" => false, "can_reconcile" => false)
      [{ request_id: }, { discover: true }].each do |parameters|
        post reconcile_path, params: parameters.merge(company_id: company.id), as: :json
        expect(response).to have_http_status(422)
        expect(json_response.fetch("codes")).to eq(["mercury_recovery_unavailable"])
      end
      expect(lookup).not_to have_been_requested
      expect(discovery).not_to have_been_requested
      expect(payout.reload).to be_pre_network_dispatch
    end

    it "restricts the original run, payout and receipt to the active workspace owner" do
      prepare_before_wire
      sign_in owner
      token = verify_token
      other_company = create(:company)
      other_run = PayrollRun.create!(company:, period: Date.new(2026, 12, 1), currency: "USD", accounts_reviewer: accounts, final_reviewer: owner)
      sign_in accounts
      expect(reviewed_payout).to include("can_verify_undispatched" => false)
      post verify_path, params: { company_id: company.id }, as: :json
      expect(response).to have_http_status(403)
      post resume_path, params: { company_id: company.id, resume_token: token }, as: :json
      expect(response).to have_http_status(403)

      sign_in owner
      post verify_path, params: { company_id: other_company.id }, as: :json
      expect(response).to have_http_status(409)
      post "/api/v1/payroll_runs/#{other_run.id}/mercury_usd_payments/#{payout.id}/resume_original",
        params: { company_id: company.id, resume_token: token }, as: :json
      expect(response).to have_http_status(404)
      expect(payout.reload).to be_pre_network_dispatch
      expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    end

    it "hides eligibility and holds the payout when the pilot is off, the data is legacy, or the environment is live" do
      prepare_before_wire
      sign_in owner
      token = verify_token
      scenarios = [[nil, {}, "held_before_sending", false], ["1", { environment: "live" }, "submission_uncertain", true],
        ["1", { environment: "sandbox", dispatch_phase: nil, dispatch_fingerprint: nil }, "submission_uncertain", true]]
      scenarios.each do |flag, changes, status, can_reconcile|
        allow(ENV).to receive(:[]).with(pilot).and_return(flag)
        payout.reload.update!(changes)
        expect(reviewed_payout).to include("payout_status" => status, "can_verify_undispatched" => false, "can_reconcile" => can_reconcile)
        post verify_path, params: { company_id: company.id }, as: :json
        expect(response).to have_http_status(422)
        post resume_path, params: { company_id: company.id, resume_token: token }, as: :json
        expect(response).to have_http_status(409)
      end
      expect(payout.reload).to have_attributes(provider_request_id: nil, released_at: nil)
      expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    end

    it "rejects invalid route IDs, unexpected body keys and query-string tokens before a provider call" do
      prepare_before_wire
      sign_in owner
      token = verify_token
      post "#{payments_path}/#{payout.id}junk/verify_undispatched", params: { company_id: company.id }, as: :json
      expect(response).to have_http_status(400)
      post resume_path, params: { company_id: company.id, resume_token: token, amount: 1 }, as: :json
      expect(response).to have_http_status(400)
      post "#{resume_path}?resume_token=synthetic-query-input", params: { company_id: company.id }, as: :json
      expect(response).to have_http_status(400)
      post resume_path, params: { company_id: company.id, resume_token: [token] }, as: :json
      expect(response).to have_http_status(400)
      post resume_path, params: { company_id: company.id, resume_token: "#{token}x" }, as: :json
      expect(response).to have_http_status(422)
      expect(json_response.fetch("codes")).to eq(["pre_network_receipt_invalid"])
      source = PayrollMercuryConnection.find_by!(company:)
      source.update!(api_token: "synthetic-rotated-token")
      source.update!(verified_at: Time.current, verified_version: source.credential_version, verified_by: owner)
      expect(reviewed_payout).to include("can_verify_undispatched" => false)
      post verify_path, params: { company_id: company.id }, as: :json
      expect(response).to have_http_status(422)
      expect(json_response.fetch("codes")).to eq(["pre_network_dispatch_changed"])
      expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    end

    it "keeps the original claim held after the verification token expires" do
      prepare_before_wire
      sign_in owner
      token = verify_token
      travel 11.minutes

      post resume_path, params: { company_id: company.id, resume_token: token }, as: :json
      expect(response).to have_http_status(422)
      expect(json_response.fetch("codes")).to eq(["pre_network_receipt_invalid"])
      expect(payout.reload).to be_pre_network_dispatch
      expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    end
  end
end
