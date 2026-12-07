# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryUsdPayment do
  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
  end

  include_context "approved mercury USD consultant payroll"

  let(:service) { described_class.new(run) }
  let(:accepted) { mercury_request("paymentMethod" => "ach", "amount" => 5_000) }
  let(:payout) do
    approve_usd_revision
    stub_ach_recipient
    service.link!(actor: owner, employment_id: employment.id, recipient_id:)
  end

  def enable_pilot
    allow(ENV).to receive(:[]).with(Payroll::MercuryUsdPayment::PRE_NETWORK_SWITCH).and_return("1")
  end

  def durable_payout(id)
    Thread.new { PayrollMercuryUsdPayout.connection_pool.with_connection { PayrollMercuryUsdPayout.find(id) } }.value
  end

  def stop_before_wire
    allow(service).to receive(:admit_wire!).and_raise(SignalException.new("TERM"))
    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(SignalException)
    allow(service).to receive(:admit_wire!).and_call_original
  end

  it "keeps the legacy path unchanged while the independent pilot is off" do
    allow(ENV).to receive(:[]).with(described_class::PRE_NETWORK_SWITCH).and_return(nil)
    sent = stub_mercury_write(mercury_json(accepted))

    service.submit!(actor: owner, payout_id: payout.id)

    expect(payout.reload).to have_attributes(dispatch_phase: nil, provider_request_id: request_id)
    expect(sent).to have_been_requested.once
    expect { service.verify_pre_network!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
  end

  it "commits wire admission before the sandbox POST without changing the envelope" do
    enable_pilot
    marker = payout.idempotency_key
    post = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do |posted|
      expect(durable_payout(payout.id)).to have_attributes(
        dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE, provider_request_id: nil, submitted_by_id: owner.id)
      expect(JSON.parse(posted.body)).to include("amount" => 5_000, "recipientId" => recipient_id,
        "paymentMethod" => "ach", "idempotencyKey" => marker, "note" => marker)
      mercury_json(accepted)
    end

    expect(service.submit!(actor: owner, payout_id: payout.id)).to have_attributes(provider_request_id: request_id)
    expect(post).to have_been_requested.once
  end

  it "proves a crash before admission locally and resumes the exact marked payout once" do
    enable_pilot
    stop_before_wire
    claim = durable_payout(payout.id)
    expect(claim).to be_pre_network_dispatch
    WebMock.reset_executed_requests!

    expect { service.verify_pre_network!(actor: accounts, payout_id: payout.id) }.to raise_error(Payroll::Workflow::NotAuthorized)
    receipt = service.verify_pre_network!(actor: owner, payout_id: payout.id)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    post = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do |posted|
      expect(JSON.parse(posted.body)).to include("idempotencyKey" => claim.idempotency_key, "note" => claim.idempotency_key)
      overlapping = Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          described_class.new(PayrollRun.find(run.id)).resume_pre_network!(actor: User.find(owner.id), payout_id: payout.id, receipt:)
        rescue Payroll::MercuryPayment::Blocked => error
          error.codes
        end
      end
      expect(Timeout.timeout(15) { overlapping.value }).to eq(["submission_uncertain"])
      mercury_json(accepted)
    end
    expect { service.resume_pre_network!(actor: owner, payout_id: payout.id, receipt: "#{receipt}x") }
      .to raise_error(Payroll::MercuryPayment::Blocked)
    service.resume_pre_network!(actor: owner, payout_id: payout.id, receipt:)
    expect { service.resume_pre_network!(actor: owner, payout_id: payout.id, receipt:) }
      .to raise_error(Payroll::MercuryPayment::Blocked)

    expect(payout.reload).to have_attributes(submitted_at: claim.submitted_at, submitted_by_id: claim.submitted_by_id,
      idempotency_key: claim.idempotency_key, provider_request_id: request_id, dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE)
    expect(post).to have_been_requested.once
  end

  it "lets the owner release a durable sandbox claim after the connection and pilot change" do
    enable_pilot
    stop_before_wire
    claim = durable_payout(payout.id)
    expect(claim).to be_pre_network_dispatch
    verified_connection.update!(source_account_id: SecureRandom.uuid)
    WebMock.reset_executed_requests!

    expect { service.verify_pre_network!(actor: owner, payout_id: claim.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["connection_missing"]) }
    allow(ENV).to receive(:[]).with(described_class::PRE_NETWORK_SWITCH).and_return(nil)
    expect { service.release!(actor: accounts, payout_id: claim.id) }.to raise_error(Payroll::Workflow::NotAuthorized)
    expect(service.review(actor: accounts).dig(:lines, 0, "payout", "can_release")).to be(false)
    fingerprint = claim.dispatch_fingerprint
    claim.update_column(:dispatch_fingerprint, "invalid-proof")
    expect { service.release!(actor: owner, payout_id: claim.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_releasable"]) }
    claim.update_column(:dispatch_fingerprint, fingerprint)
    held_review = service.review(actor: owner).dig(:lines, 0, "payout")
    released = service.release!(actor: owner, payout_id: claim.id).reload
    expect(held_review).to include("can_release" => true, "can_verify_undispatched" => false, "can_relink" => false)
    expect(released.released_at).to be_present
    expect(released.attributes.except("released_at", "updated_at")).to eq(claim.attributes.except("released_at", "updated_at"))
    expect(PayrollMercuryUsdPayout.open.exists?(claim.id)).to be(false)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "declines both joinable and nonjoinable ambient transactions before recording or sending" do
    enable_pilot
    payout
    WebMock.reset_executed_requests!
    [true, false].each do |joinable|
      ApplicationRecord.transaction(joinable:) do
        expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked) { |error|
          expect(error.codes).to eq(["dispatch_transaction_open"])
        }
        raise ActiveRecord::Rollback
      end
    end
    expect(durable_payout(payout.id)).to have_attributes(submitted_at: nil, dispatch_phase: nil)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "blocks a verified resume when release wins before wire admission" do
    enable_pilot
    stop_before_wire
    payout_id = payout.id
    owner_id = owner.id
    receipt = service.verify_pre_network!(actor: owner, payout_id:)
    resume_service = described_class.new(PayrollRun.find(run.id))
    waiting_for_recipient = Queue.new
    continue_resume = Queue.new
    allow(resume_service).to receive(:read_recipient!).and_wrap_original do |read, *arguments, **options|
      waiting_for_recipient << true
      Timeout.timeout(15) { continue_resume.pop }
      read.call(*arguments, **options)
    end
    WebMock.reset_executed_requests!
    resume = Thread.new do
      PayrollMercuryUsdPayout.connection_pool.with_connection do
        resume_service.resume_pre_network!(actor: User.find(owner_id), payout_id:, receipt:)
      end
    rescue Payroll::MercuryPayment::Blocked => error
      error.codes
    end

    Timeout.timeout(15) { waiting_for_recipient.pop }
    service.release!(actor: owner, payout_id:)
    continue_resume << true

    expect(Timeout.timeout(15) { resume.value }).to eq(["pre_network_dispatch_unavailable"])
    expect(durable_payout(payout_id)).to have_attributes(released_at: be_present, provider_request_id: nil,
      dispatch_phase: PayrollMercuryUsdPayout::PRE_NETWORK_PHASE, idempotency_key: payout.idempotency_key)
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  ensure
    continue_resume << true if continue_resume && resume&.alive?
    resume&.join(5)
  end

  it "never resumes a crash after wire admission even when no POST was observed" do
    enable_pilot
    allow(service).to receive(:dispatch!).and_raise(SignalException.new("TERM"))
    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(SignalException)

    expect(durable_payout(payout.id)).to have_attributes(dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE, provider_request_id: nil)
    expect { service.verify_pre_network!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect { service.release!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_releasable"]) }
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(accepted.merge("memo" => payout.idempotency_key)))
    expect(service.reconcile!(actor: owner, payout_id: payout.id, request_id:)).to have_attributes(
      provider_request_id: request_id, dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE)
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "preserves wire evidence when the transport reports that writes are disabled" do
    enable_pilot
    allow_any_instance_of(PayrollProviders::MercuryClient).to receive(:create_send_money_request)
      .and_raise(PayrollProviders::MercuryClient::WritesDisabled)

    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect(durable_payout(payout.id)).to have_attributes(dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE,
      submitted_at: be_present, submitted_by_id: owner.id, provider_request_id: nil)
    expect { service.verify_pre_network!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
  end

  it "keeps a generic HTTP rejection and empty discovery held after wire admission" do
    enable_pilot
    post = stub_mercury_write({ status: 409 })
    expect { service.submit!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict)
    stub_request(:get, "#{mercury_base}/request-send-money").with(query: hash_including("accountId" => account_id))
      .to_return(mercury_json({ "requests" => [], "page" => { "nextPage" => nil } }))
    expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect { service.verify_pre_network!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)
    expect(payout.reload).to have_attributes(dispatch_phase: PayrollMercuryUsdPayout::WIRE_PHASE, submitted_at: be_present,
      provider_request_id: nil, released_at: nil)
    expect(post).to have_been_requested.once
  end

  it "holds a legacy claim and a proof whose original source generation changed" do
    enable_pilot
    payout.update!(submitted_at: Time.current, submitted_by: owner)
    expect { service.verify_pre_network!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::MercuryPayment::Blocked)

    payout.update!(submitted_at: nil, submitted_by: nil)
    stop_before_wire
    receipt = service.verify_pre_network!(actor: owner, payout_id: payout.id)
    source = PayrollMercuryConnection.find_by!(company:)
    source.update!(api_token: "synthetic-rotated-token")
    source.update!(verified_at: Time.current, verified_version: source.credential_version, verified_by: owner)
    WebMock.reset_executed_requests!
    expect { service.resume_pre_network!(actor: owner, payout_id: payout.id, receipt:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["pre_network_dispatch_changed"]) }
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
    expect(payout.reload).to be_pre_network_dispatch
  end
end
