# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261202101700_link_india_credits_to_razorpay_payouts")
require Rails.root.join("db/migrate/20261206132000_add_dispatch_payload_digest_to_payroll_razorpay_payouts")

RSpec.describe LinkIndiaCreditsToRazorpayPayouts do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }

  before do
    @schema = "razorpay_credit_rollback_#{SecureRandom.hex(8)}"
    @original_search_path = connection.schema_search_path
    connection.execute("CREATE SCHEMA #{@schema}")
    connection.schema_search_path = @schema
    connection.execute(<<~SQL)
      CREATE TABLE payroll_india_handoffs (id bigint PRIMARY KEY);
      CREATE TABLE payroll_razorpay_payouts (id bigint PRIMARY KEY);
      CREATE TABLE payroll_india_credits (
        id bigint PRIMARY KEY,
        payroll_india_handoff_id bigint NOT NULL REFERENCES payroll_india_handoffs (id),
        amount_minor bigint NOT NULL
      );
    SQL
    migration.migrate(:up)
  end

  after do
    connection.schema_search_path = @original_search_path
    connection.execute("DROP SCHEMA IF EXISTS #{@schema} CASCADE")
  end

  def rollback
    connection.transaction(requires_new: true) { migration.migrate(:down) }
  end

  def expect_original_schema
    handoff = connection.columns(:payroll_india_credits).find { |column| column.name == "payroll_india_handoff_id" }
    expect(handoff.null).to be(false)
    expect(connection.foreign_key_exists?(:payroll_india_credits, :payroll_india_handoffs)).to be(true)
    expect(connection.column_exists?(:payroll_india_credits, :payroll_razorpay_payout_id)).to be(false)
    expect(connection.column_exists?(:payroll_razorpay_payouts, :credit_settled_at)).to be(false)
  end

  def expect_protected_schema
    expect(connection.foreign_key_exists?(:payroll_india_credits, :payroll_razorpay_payouts)).to be(true)
    expect(connection.check_constraint_exists?(:payroll_india_credits, name: "payroll_india_credit_one_source")).to be(true)
  end

  it "restores the original schema when neither table contains data" do
    rollback
    expect_original_schema
  end

  it "keeps handoff credits and unmarked payouts when restoring the original schema" do
    connection.execute("INSERT INTO payroll_india_handoffs (id) VALUES (1)")
    connection.execute("INSERT INTO payroll_razorpay_payouts (id) VALUES (1)")
    connection.execute("INSERT INTO payroll_india_credits (id, payroll_india_handoff_id, amount_minor) VALUES (1, 1, 1000)")

    rollback

    expect_original_schema
    expect(connection.select_rows("SELECT id, payroll_india_handoff_id, amount_minor FROM payroll_india_credits")).to eq([[1, 1, 1000]])
    expect(connection.select_values("SELECT id FROM payroll_razorpay_payouts")).to eq([1])
  end

  it "preserves a payout-linked credit even before local settlement" do
    connection.execute("INSERT INTO payroll_razorpay_payouts (id) VALUES (1)")
    connection.execute("INSERT INTO payroll_india_credits (id, payroll_razorpay_payout_id, amount_minor) VALUES (1, 1, 1000)")

    expect { rollback }.to raise_error(ActiveRecord::IrreversibleMigration, /Preserve recorded Razorpay credit/)

    expect_protected_schema
    expect(connection.select_rows("SELECT payroll_india_handoff_id, payroll_razorpay_payout_id, amount_minor FROM payroll_india_credits"))
      .to eq([[nil, 1, 1000]])
  end

  it "preserves a payout settlement marker even without its credit row" do
    connection.execute("INSERT INTO payroll_razorpay_payouts (id, credit_settled_at) VALUES (1, TIMESTAMP '2026-12-01 12:00:00')")
    original = connection.select_value("SELECT credit_settled_at FROM payroll_razorpay_payouts")

    expect { rollback }.to raise_error(ActiveRecord::IrreversibleMigration, /Preserve recorded Razorpay credit/)

    expect_protected_schema
    expect(connection.select_value("SELECT credit_settled_at FROM payroll_razorpay_payouts")).to eq(original)
  end

  context "with the dispatch evidence column" do
    let(:dispatch_migration) { AddDispatchPayloadDigestToPayrollRazorpayPayouts.new }

    before { dispatch_migration.migrate(:up) }

    it "allows a downgrade when the dispatch evidence column has not been used" do
      connection.execute("INSERT INTO payroll_razorpay_payouts (id) VALUES (1)")

      dispatch_migration.migrate(:down)

      expect(connection.column_exists?(:payroll_razorpay_payouts, :dispatch_payload_digest)).to be(false)
      expect(connection.select_values("SELECT id FROM payroll_razorpay_payouts")).to eq([1])
    end

    it "refuses a downgrade that would lose dispatch evidence" do
      connection.execute("INSERT INTO payroll_razorpay_payouts (id, dispatch_payload_digest) VALUES (1, repeat('a', 64))")

      expect do
        connection.transaction(requires_new: true) { dispatch_migration.migrate(:down) }
      end.to raise_error(ActiveRecord::IrreversibleMigration, /Preserve the recorded Razorpay payout dispatch evidence/)

      expect(connection.select_value("SELECT dispatch_payload_digest FROM payroll_razorpay_payouts")).to eq("a" * 64)
    end
  end
end
