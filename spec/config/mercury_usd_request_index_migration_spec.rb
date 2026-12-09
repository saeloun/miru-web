# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261203123000_prevent_duplicate_mercury_usd_requests")

RSpec.describe PreventDuplicateMercuryUsdRequests do
  let(:connection) { ActiveRecord::Base.connection }
  let(:migration) { described_class.new }
  let(:index_name) { "index_mercury_usd_payouts_on_unique_request" }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :deletion
    DatabaseCleaner.start
    raise "Concurrent index specs must not run in a transaction" if connection.open_transactions.positive?

    @schema = "mercury_usd_index_spec_#{SecureRandom.hex(8)}"
    @original_search_path = connection.schema_search_path
    connection.execute("CREATE SCHEMA #{@schema}")
    connection.schema_search_path = @schema
    connection.execute(<<~SQL)
      CREATE TABLE payroll_mercury_usd_payouts (
        id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
        company_id bigint NOT NULL,
        environment varchar NOT NULL,
        provider_request_id varchar
      )
    SQL
  end

  after do
    connection.schema_search_path = @original_search_path if @original_search_path
    connection.execute("DROP SCHEMA IF EXISTS #{@schema} CASCADE") if @schema
  end

  def index
    connection.indexes(:payroll_mercury_usd_payouts).find { |definition| definition.name == index_name }
  end

  def index_oid
    connection.select_value("SELECT '#{index_name}'::regclass::oid")
  end

  it "leaves the exact valid index untouched on retry and removes it on rollback" do
    migration.migrate(:up)
    original_oid = index_oid

    migration.migrate(:up)

    expect(index_oid).to eq(original_oid)
    expect(index).to be_valid
    expect(index.where).to eq("(provider_request_id IS NOT NULL)")
    migration.migrate(:down)
    expect(index).to be_nil
  end

  it "rebuilds a failed concurrent index once the input rows have been repaired" do
    connection.execute(<<~SQL)
      INSERT INTO payroll_mercury_usd_payouts (company_id, environment, provider_request_id)
      VALUES (1, 'sandbox', 'request'), (1, 'sandbox', 'request'), (1, 'sandbox', NULL), (1, 'sandbox', NULL)
    SQL
    expect { migration.migrate(:up) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(index).not_to be_valid
    invalid_oid = index_oid
    connection.execute("UPDATE payroll_mercury_usd_payouts SET provider_request_id = 'corrected' WHERE id = 2")

    migration.migrate(:up)

    expect(index).to be_valid
    expect(index_oid).not_to eq(invalid_oid)
    expect(connection.select_value("SELECT COUNT(*) FROM payroll_mercury_usd_payouts")).to eq(4)
    expect do
      connection.execute("INSERT INTO payroll_mercury_usd_payouts (company_id, environment, provider_request_id) VALUES (1, 'sandbox', 'request')")
    end.to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "refuses to replace or roll back a conflicting valid index" do
    connection.execute(<<~SQL)
      CREATE UNIQUE INDEX #{index_name} ON payroll_mercury_usd_payouts
        (company_id, environment, provider_request_id COLLATE "C") WHERE provider_request_id IS NOT NULL
    SQL
    original_oid = index_oid

    expect { migration.migrate(:up) }.to raise_error(StandardError, /#{index_name}.*definition/)
    expect { migration.migrate(:down) }.to raise_error(StandardError, /#{index_name}.*definition/)
    expect(index).to be_valid
    expect(index_oid).to eq(original_oid)
  end
end
