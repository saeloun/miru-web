# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261202101700_link_india_credits_to_razorpay_payouts")
require Rails.root.join("db/migrate/20261202101800_validate_razorpay_credit_constraints")

RSpec.describe ValidateRazorpayCreditConstraints do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }
  let(:index_name) { described_class::INDEX_NAME }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :deletion, { except: %w[ar_internal_metadata schema_migrations] }
    expect(connection.open_transactions).to eq(0)
    @original_search_path = connection.schema_search_path
    @schema = "razorpay_credit_validation_#{SecureRandom.hex(8)}"
    connection.execute("CREATE SCHEMA #{@schema}")
    connection.schema_search_path = @schema
    connection.execute(<<~SQL)
      CREATE TABLE payroll_razorpay_payouts (id bigint PRIMARY KEY);
      CREATE TABLE payroll_india_credits (id bigint PRIMARY KEY, payroll_india_handoff_id bigint NOT NULL);
      INSERT INTO payroll_razorpay_payouts (id) VALUES (1);
    SQL
    LinkIndiaCreditsToRazorpayPayouts.new.migrate(:up)
  end

  after do
    if @schema
      connection.schema_search_path = @original_search_path
      connection.execute("DROP SCHEMA IF EXISTS #{@schema} CASCADE")
    end
  end

  it "resumes validation with an existing valid unique index" do
    migration.migrate(:up)
    migration.migrate(:up)

    expect(connection.index_exists?(:payroll_india_credits, name: index_name, unique: true, valid: true)).to be(true)
  end

  it "repairs the invalid index left by an interrupted concurrent build" do
    connection.execute("INSERT INTO payroll_india_credits VALUES (1, NULL, 1), (2, NULL, 1)")
    expect { migration.migrate(:up) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(connection.index_exists?(:payroll_india_credits, name: index_name, valid: false)).to be(true)
    connection.execute("DELETE FROM payroll_india_credits WHERE id = 2")

    migration.migrate(:up)

    expect(connection.index_exists?(:payroll_india_credits, name: index_name, unique: true, valid: true)).to be(true)
  end

  it "retains uniqueness on rollback when payout credit has been recorded" do
    migration.migrate(:up)
    connection.execute("INSERT INTO payroll_india_credits VALUES (1, NULL, 1)")

    expect { migration.migrate(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /Preserve uniqueness/)
    expect(connection.index_exists?(:payroll_india_credits, name: index_name, unique: true, valid: true)).to be(true)
    expect(connection.select_value("SELECT payroll_razorpay_payout_id FROM payroll_india_credits WHERE id = 1")).to eq(1)
  end

  it "allows a rollback before the index protects any payout credit" do
    migration.migrate(:up)
    migration.migrate(:down)

    expect(connection.index_exists?(:payroll_india_credits, name: index_name)).to be(false)
  end
end
