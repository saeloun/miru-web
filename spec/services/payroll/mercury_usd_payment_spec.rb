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

  it "settles current USD PTO once, retains it on refresh failure and reopens it on a verified reversal", :usd_ach_pto do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    expect(reservation).to have_attributes(kind: "reserved", payroll_revision_id: revision.id, amount_minor: 2_976)
    expect(payout.amount_minor).to eq(497_024)
    request = mercury_request("paymentMethod" => "ach", "amount" => 4_970.24)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    request_url = "#{mercury_base}/request-send-money/#{request_id}"
    transaction_url = %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}
    stub_request(:get, request_url).to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -4_970.25)] }))
    expect(service.refresh!(actor: owner, payout_id: payout.id)).not_to be_settled
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)

    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -4_970.24)] }))
    settled_at = service.refresh!(actor: owner, payout_id: payout.id).settled_at
    settled = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    expect(settled).to have_attributes(kind: "settled", payroll_revision_id: revision.id, previous_recovery_id: reservation.id)
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to change(PayrollPtoRecovery, :count)

    stub_request(:get, transaction_url).to_timeout
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict)
    expect(payout.reload).to have_attributes(payout_status: "sent", transaction_status: "sent", settled_at:)
    expect(payout).to be_settled

    stub_request(:get, request_url).to_return(mercury_json(request))
    stub_request(:get, transaction_url).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "reversed", "amount" => -4_970.24)] }))
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "reversed", request_status: "approved",
      transaction_status: "reversed", settled_at:)
    expect(payout).not_to be_settled
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
      kind: "returned_review", payroll_revision_id: revision.id, previous_recovery_id: settled.id)
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to change(PayrollPtoRecovery, :count)
    expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_relink")).to be(false)
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("payout_in_progress") }
  end

  context "when bank evidence and PTO reconciliation need separate recovery", :usd_ach_pto do
    let(:request_url) { "#{mercury_base}/request-send-money/#{request_id}" }
    let(:transaction_url) { %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions} }
    let(:request) { mercury_request("paymentMethod" => "ach", "amount" => 4_970.24) }

    before do
      record_synthetic_pto_treatment(unpaid_hours: "1")
      approve_usd_revision
      stub_ach_recipient
      @linked_payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
      stub_mercury_write(mercury_json(request))
      service.submit!(actor: owner, payout_id: @linked_payout.id)
      stub_request(:get, request_url).to_return(mercury_json(request.merge("status" => "approved")))
    end

    def report_transaction(status)
      stub_request(:get, transaction_url).to_return(mercury_json(
        { "total" => 1, "transactions" => [mercury_transaction("status" => status, "amount" => -4_970.24)] }))
    end

    it "keeps sent evidence, prevents invoice issuance, and settles on a matching refresh" do
      report_transaction("sent")
      allow(Payroll::PtoRecovery).to receive(:settle!).and_raise(Payroll::Workflow::Conflict, "Synthetic PTO settlement failed")

      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
      @linked_payout.reload
      expect(@linked_payout.transaction_status).to eq("sent")
      expect(@linked_payout.provider_transaction_id).to eq(mercury_transaction.fetch("id"))
      expect(@linked_payout.settled_at).to be_present
      expect(@linked_payout).to be_pto_reconciliation_required
      expect(@linked_payout).not_to be_settled
      expect(service.review(actor: owner).fetch(:lines).sole.dig("payout", "pto_reconciliation_required")).to be(true)
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("reserved")
      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)

      allow(Payroll::PtoRecovery).to receive(:settle!).and_call_original
      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.to have_enqueued_job(PayrollConsultantInvoiceIssueJob).once
      expect(@linked_payout.reload).to be_settled
      expect(@linked_payout).not_to be_pto_reconciliation_required
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("settled")
      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    end

    it "binds the verified transaction on an older sent row with missing transaction evidence" do
      report_transaction("sent")
      @linked_payout.update_columns(payout_status: "sent", settled_at: Time.current)
      expect(@linked_payout).not_to be_settled

      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.to have_enqueued_job(PayrollConsultantInvoiceIssueJob).once
      expect(@linked_payout.reload.transaction_status).to eq("sent")
      expect(@linked_payout.provider_transaction_id).to eq(mercury_transaction.fetch("id"))
      expect(@linked_payout).to be_settled
    end

    it "keeps PTO reconciliation open when a matching ACH reverses before PTO settles" do
      reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
      report_transaction("sent")
      allow(Payroll::PtoRecovery).to receive(:settle!).and_raise(Payroll::Workflow::Conflict, "Synthetic PTO settlement failed")

      sent = service.refresh!(actor: owner, payout_id: @linked_payout.id)
      expect(sent).to be_pto_reconciliation_required
      expect(sent.settled_at).to be_present

      report_transaction("reversed")
      2.times do |attempt|
        @linked_payout.update!(pto_reconciliation_required: false) if attempt.positive?
        expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }
          .not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
        expect(@linked_payout.reload).to have_attributes(payout_status: "reversed", transaction_status: "reversed",
          provider_transaction_id: sent.provider_transaction_id, settled_at: sent.settled_at, pto_reconciliation_required: true)
        expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
      end
    end

    it "holds reserved PTO when the first verified ACH transaction is reversed" do
      reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
      expect(@linked_payout.reload).to have_attributes(transaction_status: nil, settled_at: nil)

      %w[reversed sent reversed].each do |status|
        report_transaction(status)
        expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }
          .not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
        @linked_payout.reload
        expect(@linked_payout.pto_reconciliation_required?).to be(true)
        expect(@linked_payout).to have_attributes(payout_status: "reversed", transaction_status: "reversed",
          provider_transaction_id: mercury_transaction.fetch("id"), settled_at: nil, released_at: nil)
        expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
      end
    end

    it "keeps reversal evidence and retries the local return without undoing the bank status" do
      report_transaction("sent")
      service.refresh!(actor: owner, payout_id: @linked_payout.id)
      report_transaction("reversed")
      allow(Payroll::PtoRecovery).to receive(:returned!) { ActiveRecord::Base.connection.select_value("SELECT 1 / 0") }

      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
      expect(@linked_payout.reload.transaction_status).to eq("reversed")
      expect(@linked_payout).to be_pto_reconciliation_required
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("settled")

      allow(Payroll::PtoRecovery).to receive(:returned!).and_call_original
      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
      expect(@linked_payout.reload.transaction_status).to eq("reversed")
      expect(@linked_payout).not_to be_pto_reconciliation_required
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:).kind).to eq("returned_review")
      expect { service.refresh!(actor: owner, payout_id: @linked_payout.id) }.not_to change(PayrollPtoRecovery, :count)
    end

    it "reconciles a legacy reservation carried to a later revision with the exact original ACH line" do
      original = @linked_payout.payroll_revision
      carried = approve_revision(payload: original.payroll_payload.deep_dup, parent: original.digest)
      Payroll::PtoRecovery.release!(run, protected_employment_ids: [])
      Payroll::PtoRecovery.reserve!(run, carried)
      inherited = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
      expect(inherited).to have_attributes(kind: "reserved", payroll_revision_id: carried.id)

      report_transaction("sent")
      expect(service.refresh!(actor: owner, payout_id: @linked_payout.id)).to be_settled
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
        kind: "settled", payroll_revision_id: carried.id, previous_recovery_id: inherited.id)

      report_transaction("reversed")
      expect(service.refresh!(actor: owner, payout_id: @linked_payout.id).transaction_status).to eq("reversed")
      expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
        kind: "returned_review", payroll_revision_id: carried.id)
    end

    %w[sent reversed].each do |status|
      it "backfills the hold and preserves it on rollback for an older #{status} payout" do
        require Rails.root.join("db/migrate/20261206225700_add_pto_reconciliation_required_to_mercury_usd_payouts")
        migration = AddPtoReconciliationRequiredToMercuryUsdPayouts.new
        if status == "reversed"
          report_transaction("sent")
          service.refresh!(actor: owner, payout_id: @linked_payout.id)
        end
        @linked_payout.update_columns(payout_status: status, transaction_status: status,
          provider_transaction_id: mercury_transaction.fetch("id"), settled_at: Time.current)

        migration.migrate(:down)
        migration.migrate(:up)

        expect(@linked_payout.reload).to be_pto_reconciliation_required
        expect(@linked_payout).not_to be_settled
        expect(migration).to receive(:execute).with("LOCK TABLE payroll_mercury_usd_payouts IN ACCESS EXCLUSIVE MODE").ordered.and_call_original
        expect(migration).to receive(:select_value)
          .with("SELECT EXISTS(SELECT 1 FROM payroll_mercury_usd_payouts WHERE pto_reconciliation_required)").ordered.and_call_original
        expect { migration.migrate(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /Resolve open ACH PTO reconciliation/)
      end
    end
  end

  it "retains a matching ACH reversal that overlaps the first sent refresh", :usd_ach_pto do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 4_970.24)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(request.merge("status" => "approved")))

    fetching_reversal = true
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}).to_return(lambda do |_lookup|
      status = "sent"
      if fetching_reversal
        fetching_reversal = false
        overlap = described_class.new(PayrollRun.find(run.id)).refresh!(actor: owner, payout_id: payout.id)
        expect(overlap).to be_settled
        status = "reversed"
      end
      mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => status, "amount" => -4_970.24)] })
    end)

    result = service.refresh!(actor: owner, payout_id: payout.id)
    expect(result.slice("transaction_status", "payout_status")).to eq("transaction_status" => "reversed", "payout_status" => "reversed")
    expect(result.settled_at).to be_present
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
      kind: "returned_review", payroll_revision_id: revision.id, amount_minor: 2_976)
  end

  it "keeps a rejected approval when an older pending read finishes last" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions})
      .to_return(mercury_json({ "total" => 0, "transactions" => [] }))

    pending_read = true
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(lambda do |_lookup|
      if pending_read
        pending_read = false
        overlap = described_class.new(PayrollRun.find(run.id)).refresh!(actor: owner, payout_id: payout.id)
        expect(overlap).to have_attributes(payout_status: "rejected", request_status: "rejected")
        mercury_json(request.merge("status" => "pendingApproval"))
      else
        mercury_json(request.merge("status" => "rejected"))
      end
    end)

    expect(service.refresh!(actor: owner, payout_id: payout.id)).to have_attributes(
      payout_status: "rejected", request_status: "rejected", failure_reason: "rejected")
  end

  it "settles the same ACH transaction when sent overlaps its first pending refresh" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(request.merge("status" => "approved")))

    sent_read = true
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}).to_return(lambda do |_lookup|
      status = "pending"
      if sent_read
        sent_read = false
        overlap = described_class.new(PayrollRun.find(run.id)).refresh!(actor: owner, payout_id: payout.id)
        expect(overlap).to have_attributes(transaction_status: "pending", provider_transaction_id: mercury_transaction.fetch("id"))
        status = "sent"
      end
      mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => status, "amount" => -5_000)] })
    end)

    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "sent", transaction_status: "sent", settled_at: be_present)
  end

  it "settles the same transaction after a blocked refresh commits during its sent lookup", :committed_ach_profile, :usd_ach_pto do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "status" => "approved", "amount" => 4_970.24)
    write = stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))
    transaction = mercury_transaction("amount" => -4_970.24)
    reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)
    transaction_url = %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}
    sent_read = true
    stub_request(:get, transaction_url).to_return do
      status = "blocked"
      if sent_read
        sent_read = false
        expect(ApplicationRecord.connection.transaction_open?).to be(false)
        refresh = Thread.new do
          ApplicationRecord.connection_pool.with_connection do
            described_class.new(PayrollRun.find(run.id)).refresh!(actor: User.find(owner.id), payout_id: payout.id)
          end
        end
        blocked = Timeout.timeout(30) { refresh.value }
        expect(blocked).to have_attributes(transaction_status: "blocked", provider_transaction_id: transaction.fetch("id"), settled_at: nil)
        expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)
        status = "sent"
      end
      mercury_json({ "total" => 1, "transactions" => [transaction.merge("status" => status)] })
    ensure
      refresh&.join(5)
    end

    expect do
      result = service.refresh!(actor: owner, payout_id: payout.id)
      expect(result).to have_attributes(payout_status: "sent", transaction_status: "sent",
        provider_transaction_id: transaction.fetch("id"), settled_at: be_present)
      expect(result).to be_settled
    end.to have_enqueued_job(PayrollConsultantInvoiceIssueJob).once
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
      kind: "settled", payroll_revision_id: revision.id, previous_recovery_id: reservation.id)

    conflicting = transaction.merge("id" => SecureRandom.uuid, "status" => "sent")
    stub_request(:get, transaction_url).to_return(mercury_json({ "total" => 1, "transactions" => [conflicting] }))
    expect { service.refresh!(actor: owner, payout_id: payout.id) }.to raise_error(Payroll::Workflow::Conflict, /Refresh again/)
    expect(payout.reload.provider_transaction_id).to eq(transaction.fetch("id"))
    expect(write).to have_been_requested.once
  end

  it "keeps a verified reversal when older pending and sent observations overlap it" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "status" => "approved")
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: payout.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))

    observations = %w[sent reversed pending]
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}).to_return(lambda do |_lookup|
      status = observations.shift
      if status == "sent"
        overlap = described_class.new(PayrollRun.find(run.id)).refresh!(actor: owner, payout_id: payout.id)
        expect(overlap).to have_attributes(transaction_status: "reversed", settled_at: nil)
      elsif status == "reversed"
        overlap = described_class.new(PayrollRun.find(run.id)).refresh!(actor: owner, payout_id: payout.id)
        expect(overlap).to have_attributes(transaction_status: "pending", settled_at: nil)
      end
      mercury_json({ "total" => 1, "transactions" => [mercury_transaction("status" => status, "amount" => -5_000)] })
    end)

    expect { service.refresh!(actor: owner, payout_id: payout.id) }.not_to have_enqueued_job(PayrollConsultantInvoiceIssueJob)
    expect(payout.reload).to have_attributes(payout_status: "reversed", transaction_status: "reversed", settled_at: nil)
  end

  it "keeps the original USD PTO reservation through an unchanged revision and a safe ACH relink", :usd_ach_pto do
    record_synthetic_pto_treatment(unpaid_hours: "1")
    revision = approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    reservation = PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)

    carried = approve_revision(payload: revision.payroll_payload.deep_dup, parent: revision.digest)
    expect(carried.number).to eq(2)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)

    employment.with_lock do
      employment.employee_record.update!(private_details: us_bank.merge("bank_routing_number" => "011000015"))
    end
    stub_ach_recipient("011000015")
    replacement = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    expect(replacement).to have_attributes(payroll_revision_id: revision.id, amount_minor: payout.amount_minor)
    expect(replacement.idempotency_key).not_to eq(payout.idempotency_key)
    expect(payout.reload).to have_attributes(released_at: be_present, submitted_at: nil)
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to eq(reservation)

    request = mercury_request("paymentMethod" => "ach", "amount" => 4_970.24)
    stub_mercury_write(mercury_json(request))
    service.submit!(actor: owner, payout_id: replacement.id)
    stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}")
      .to_return(mercury_json(request.merge("status" => "approved")))
    stub_request(:get, %r{#{Regexp.escape(mercury_base)}/account/#{account_id}/transactions}).to_return(mercury_json(
      { "total" => 1, "transactions" => [mercury_transaction("status" => "sent", "amount" => -4_970.24)] }))

    expect(service.refresh!(actor: owner, payout_id: replacement.id)).to be_settled
    expect(PayrollPtoRecovery.heads.find_by!(payroll_run: run, employment:)).to have_attributes(
      kind: "settled", payroll_revision_id: revision.id, previous_recovery_id: reservation.id)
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

  it "allows a corrected ACH amount only after the unsubmitted payout is released", :ach_release do
    revision = approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    revise = -> do
      Payroll::ConsultantRevision.new(run, actor: accounts).create!(
        consultants: [{ employment_id: employment.id, acknowledged: true, other_earning: "100" }],
        cutoff: Date.current.iso8601, expected_digest: revision.digest, idempotency_key: "correct-ach-amount")
    end

    expect(&revise).to raise_error(Payroll::Workflow::Conflict, /must stay unchanged/)
    service.release!(actor: owner, payout_id: payout.id)

    revised = revise.call
    workflow.approve!(actor: accounts, stage: "accounts", expected_digest: revised.digest)
    workflow.approve!(actor: owner, stage: "final", expected_digest: revised.digest)
    replacement = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    expect(replacement).to have_attributes(payroll_revision_id: revised.id, amount_minor: 510_000)
    expect(payout.reload).to have_attributes(released_at: be_present, payroll_revision_id: revision.id, amount_minor: 500_000)
  end

  it "keeps an ACH payout held when any claim or bank evidence remains", :ach_release do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    evidence = [{ submitted_at: Time.current }, { submitted_by: owner }, { provider_request_id: request_id },
      { provider_transaction_id: mercury_transaction.fetch("id") }, { request_status: "pendingApproval" }, { transaction_status: "sent" },
      { settled_at: Time.current }, { failure_reason: "provider_request_conflict" }, { pto_reconciliation_required: true },
      { payout_status: "rejected" }, { payout_status: "cancelled" }, { payout_status: "reversed" }]

    WebMock.reset_executed_requests!
    evidence.each do |attributes|
      PayrollMercuryUsdPayout.transaction(requires_new: true) do
        payout.reload.update!(**attributes)
        expect { service.release!(actor: owner, payout_id: payout.id) }
          .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_releasable"]) }
        expect(payout.reload.released_at).to be_nil
        expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_release")).to be(false)
        raise ActiveRecord::Rollback
      end
    end
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "keeps a pre-marker ACH payout open when the old dispatch outcome is unknown", :ach_release do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(idempotency_key: SecureRandom.uuid)

    WebMock.reset_executed_requests!
    expect { service.release!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_releasable"]) }
    expect(service.review(actor: owner).fetch(:lines).first.dig("payout", "can_release")).to be(false)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made

    employment.employee_record.update!(private_details: us_bank.merge("bank_routing_number" => "011000015"))
    stub_ach_recipient("011000015")
    expect { service.link!(actor: owner, employment_id: employment.id, recipient_id:) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_in_progress"]) }
    expect(PayrollMercuryUsdPayout.where(payroll_run: run)).to contain_exactly(payout)
    expect(payout.reload.released_at).to be_nil
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "holds a pre-marker ACH payout before another submit can reach Mercury", :ach_release do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    legacy_key = SecureRandom.uuid
    payout.update!(idempotency_key: legacy_key)

    stub_mercury_write(mercury_json(mercury_request("paymentMethod" => "ach", "amount" => 5_000)))
    WebMock.reset_executed_requests!
    expect { service.submit!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["submission_uncertain"]) }
    expect(service.review(actor: owner).fetch(:lines).first.fetch("payout")).to include(
      "payout_status" => "submission_uncertain", "can_release" => false, "can_relink" => false, "can_reconcile" => false)
    expect(payout.reload).to have_attributes(idempotency_key: legacy_key, payout_status: "unsent",
      released_at: nil, submitted_at: nil, submitted_by_id: nil, provider_request_id: nil)
    expect(a_request(:any, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "refuses to submit an ACH payout released during the recipient lookup", :ach_release do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    stub_request(:get, "#{mercury_base}/recipient/#{recipient_id}").to_return do
      described_class.new(PayrollRun.find(run.id)).release!(actor: owner, payout_id: payout.id)
      mercury_json(ach_recipient)
    end

    expect { service.submit!(actor: owner, payout_id: payout.id) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_unsent"]) }
    expect(payout.reload).to have_attributes(released_at: be_present, submitted_at: nil, provider_request_id: nil)
    expect(a_request(:post, %r{#{Regexp.escape(mercury_base)}})).not_to have_been_made
  end

  it "commits the ACH claim before submitting so an overlapping call cannot send again", :committed_ach_profile, :ach_release do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    endpoint = "#{mercury_base}/account/#{account_id}/request-send-money"
    request = stub_request(:post, endpoint).to_return do
      expect(ApplicationRecord.connection.transaction_open?).to be(false)
      expect(payout.reload).to have_attributes(submitted_by: owner, submitted_at: Time.current, provider_request_id: nil)
      expect { described_class.new(PayrollRun.find(run.id)).submit!(actor: owner, payout_id: payout.id) }
        .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["submission_uncertain"]) }
      expect { described_class.new(PayrollRun.find(run.id)).release!(actor: owner, payout_id: payout.id) }
        .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["payout_not_releasable"]) }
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

  it "prevents a settings edit while an admitted ACH dispatch can still send", :committed_ach_profile do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    setup = Payroll::MercurySetup.new(company)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000)
    stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do
      edit = Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          setup.save!(actor: owner, attributes: { api_token: "synthetic-rotated-token" })
          :saved
        rescue Payroll::Workflow::Conflict
          :settings_busy
        end
      end
      expect(Timeout.timeout(5) { edit.value }).to eq(:settings_busy)
      expect(ApplicationRecord.connection.transaction_open?).to be(false)
      mercury_json(request)
    ensure
      edit&.join(5)
    end

    expect(service.submit!(actor: owner, payout_id: payout.id)).to have_attributes(provider_request_id: request_id)
    expect(setup.save!(actor: owner, attributes: { api_token: "synthetic-rotated-token" })).not_to be_read_verified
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

  it "finds the original marked approval through all scoped pages and rechecks it by ID" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    cursor = SecureRandom.uuid
    query = { "accountId" => account_id, "limit" => PayrollProviders::MercuryClient::REQUESTS_PAGE_LIMIT.to_s }
    path = "#{mercury_base}/request-send-money"
    first = stub_request(:get, path).with(query:).to_return(mercury_json({
      "requests" => [request.merge("requestId" => cursor, "memo" => nil)], "page" => { "nextPage" => cursor } }))
    second = stub_request(:get, path).with(query: query.merge("start_after" => cursor)).to_return(mercury_json({
      "requests" => [request], "page" => { "nextPage" => nil } }))
    detail = stub_request(:get, "#{path}/#{request_id}").to_return(mercury_json(request.merge("status" => "approved")))

    expect { service.reconcile!(actor: accounts, payout_id: payout.id, request_id: nil, discover: true) }
      .to raise_error(Payroll::Workflow::NotAuthorized)
    expect(first).not_to have_been_requested
    expect(service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true)).to have_attributes(
      provider_request_id: request_id, request_status: "approved", payout_status: "approved", released_at: nil)
    expect(first).to have_been_requested.once
    expect(second).to have_been_requested.once
    expect(detail).to have_been_requested.once
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end

  it "keeps the ACH claim held when discovery is empty, ambiguous or incomplete" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    cursor = SecureRandom.uuid
    query = { "accountId" => account_id, "limit" => PayrollProviders::MercuryClient::REQUESTS_PAGE_LIMIT.to_s }
    path = "#{mercury_base}/request-send-money"

    [[], [request, request.merge("requestId" => cursor)]].each do |matches|
      stub_request(:get, path).with(query:).to_return(mercury_json({ "requests" => matches, "page" => { "nextPage" => nil } }))
      expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true) }
        .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["mercury_recovery_no_unique_match"]) }
    end
    stub_request(:get, path).with(query:).to_return(mercury_json({ "requests" => [request], "page" => { "nextPage" => cursor } }))
    stub_request(:get, path).with(query: query.merge("start_after" => cursor)).to_return(mercury_json({
      "requests" => [], "page" => { "nextPage" => cursor } }))
    expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["mercury_recovery_incomplete"]) }

    cursors = Array.new(described_class::MAX_RECOVERY_REQUEST_PAGES) { SecureRandom.uuid }
    scanned_pages = [nil, *cursors].each_cons(2).map do |previous, following|
      page_query = previous ? query.merge("start_after" => previous) : query
      stub_request(:get, path).with(query: page_query).to_return(mercury_json({
        "requests" => previous ? [] : [request], "page" => { "nextPage" => following } }))
    end
    overflow_page = stub_request(:get, path).with(query: query.merge("start_after" => cursors.last))
      .to_return(mercury_json({ "requests" => [], "page" => { "nextPage" => nil } }))

    expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true) }
      .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["mercury_recovery_incomplete"]) }
    expect(scanned_pages.last).to have_been_requested.once
    expect(overflow_page).not_to have_been_requested
    expect(payout.reload).to be_submission_unconfirmed
    expect(payout.released_at).to be_nil
    expect(a_request(:get, "#{path}/#{request_id}")).not_to have_been_made
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
  end

  it "keeps the ACH claim held when the provider omits or corrupts the pagination marker" do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    payout.update!(submitted_by: owner, submitted_at: Time.current)
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key)
    query = { "accountId" => account_id, "limit" => PayrollProviders::MercuryClient::REQUESTS_PAGE_LIMIT.to_s }
    path = "#{mercury_base}/request-send-money"
    detail = stub_request(:get, "#{path}/#{request_id}").to_return(mercury_json(request))

    [{}, { "nextPage" => false }, { "nextPage" => "" }, { "nextPage" => "unknown-page" }].each do |pagination|
      stub_request(:get, path).with(query:).to_return(mercury_json({ "requests" => [request], "page" => pagination }))

      expect { service.reconcile!(actor: owner, payout_id: payout.id, request_id: nil, discover: true) }
        .to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to eq(["provider_status_unavailable"]) }
    end
    expect(payout.reload).to be_submission_unconfirmed
    expect(payout.released_at).to be_nil
    expect(detail).not_to have_been_requested
    expect(a_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money")).not_to have_been_made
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

  it "keeps a recovery from binding another request while the original POST is open", :committed_ach_profile do
    approve_usd_revision
    stub_ach_recipient
    payout = service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    original_request_id = SecureRandom.uuid
    request = mercury_request("paymentMethod" => "ach", "amount" => 5_000, "memo" => payout.idempotency_key, "status" => "approved")
    lookup = stub_request(:get, "#{mercury_base}/request-send-money/#{request_id}").to_return(mercury_json(request))
    post = stub_request(:post, "#{mercury_base}/account/#{account_id}/request-send-money").to_return do
      expect(ApplicationRecord.connection.transaction_open?).to be(false)
      recovery = Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          described_class.new(PayrollRun.find(run.id)).reconcile!(actor: owner, payout_id: payout.id, request_id:)
          :reconciled
        rescue Payroll::MercuryPayment::Blocked => error
          error.codes
        end
      end
      expect(Timeout.timeout(5) { recovery.value }).to eq(["submission_uncertain"])
      expect(payout.reload.provider_request_id).to be_nil
      mercury_json(request.merge("requestId" => original_request_id))
    ensure
      recovery&.join(5)
    end

    expect(service.submit!(actor: owner, payout_id: payout.id)).to have_attributes(provider_request_id: original_request_id,
      request_status: "approved", settled_at: nil)
    expect(lookup).not_to have_been_requested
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

  it "does not link a recipient when Mercury credentials rotate during lookup" do
    approve_usd_revision
    source = PayrollMercuryConnection.find_by!(company:)
    stub_request(:get, "#{mercury_base}/recipient/#{recipient_id}").to_return do
      source.update!(api_token: "synthetic-rotated-token")
      mercury_json(ach_recipient)
    end

    expect do
      service.link!(actor: owner, employment_id: employment.id, recipient_id:)
    end.to raise_error(Payroll::MercuryPayment::Blocked) { |error| expect(error.codes).to include("connection_changed") }
    expect(PayrollMercuryUsdPayout.where(payroll_run: run)).to be_empty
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
