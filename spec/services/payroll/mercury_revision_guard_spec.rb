# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::MercuryRevisionGuard do
  include_context "approved mercury USD consultant payroll"

  it "loads retained ACH payout identities once and refreshes them on the next request" do
    revision = approve_usd_revision
    stub_ach_recipient
    payout = Payroll::MercuryUsdPayment.new(run).link!(actor: owner, employment_id: employment.id, recipient_id:)
    retained = revision.payroll_payload.fetch("lines").sole
    other = create(:employment, company:, employment_type: "Consultant")
    lines = [retained, retained.merge("employment_id" => other.id)]
    allow(run).to receive(:current_revision).and_return(revision)
    allow(revision).to receive(:payroll_payload).and_return(revision.payroll_payload.merge("lines" => lines))
    guard = described_class.new(run)
    reads = []
    listener = lambda do |*args|
      sql = args.last[:sql]
      reads << sql if sql.include?('FROM "payroll_mercury_usd_payouts"')
    end

    PayrollMercuryUsdPayout.uncached do
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
        expect(guard.retained_lines).to eq([retained])
      end
    end

    expect(reads.size).to eq(1)
    payout.update!(released_at: Time.current)
    expect(guard.retained_lines).to be_empty
    expect(guard.protected_line?(retained)).to be(false)
  end
end
