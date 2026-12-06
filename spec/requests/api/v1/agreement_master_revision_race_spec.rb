# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Agreement generation during a master revision", type: :request do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :deletion, { except: %w[ar_internal_metadata schema_migrations] }
    @threads = []
  end

  after do
    @threads.each { |thread| thread.kill if thread.alive? }
    @threads.each(&:join)
  end

  def on_connection(&work)
    Thread.new do
      Thread.current.report_on_exception = false
      ActiveRecord::Base.connection_pool.with_connection(&work)
    end.tap { |thread| @threads << thread }
  end

  it "rejects the selected old version after a concurrent edit commits" do
    company = create(:company)
    owner = create(:user, current_workspace: company, token: "synthetic-agreement-version-token")
    create(:employment, company:, user: owner, resigned_at: nil)
    owner.add_role(:owner, company)
    client = create(:client, company:)
    master = AgreementTemplate.create!(company:, created_by: owner, title: "Synthetic master",
      kind: "client", document: agreement_document, fields: agreement_fields)
    payload = { agreement: { company_id: company.id, agreement_template_id: master.id, client_id: client.id,
      template_lock_version: master.lock_version, title: "Synthetic concurrent agreement" } }
    headers = { "X-Auth-Email" => owner.email, "X-Auth-Token" => owner.token }
    edited, release = Queue.new, Queue.new

    writer = on_connection do
      master.with_lock do
        master.update!(document: agreement_document("Revised during generation"))
        edited << true
        release.pop
      end
    end
    Timeout.timeout(8) { edited.pop }

    reader = on_connection do |database|
      database.execute("SET application_name = 'miru_agreement_master_generation'")
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      browser.post "/api/v1/agreements", params: payload, headers:, as: :json
      [browser.response.status, browser.response.parsed_body]
    ensure
      database.execute("RESET application_name")
    end
    Timeout.timeout(8) do
      loop do
        break unless reader.alive?
        break if ActiveRecord::Base.connection.select_value(<<~SQL)
          SELECT EXISTS(SELECT 1 FROM pg_stat_activity
            WHERE application_name = 'miru_agreement_master_generation' AND wait_event_type = 'Lock')
        SQL
        Thread.pass
      end
    end

    release << true
    Timeout.timeout(8) { writer.value }
    status, body = Timeout.timeout(8) { reader.value }
    expect(status).to eq(409)
    expect(body.fetch("code")).to eq("agreement_template_changed")
    expect(Agreement.where(agreement_template: master)).to be_empty
  ensure
    release&.push(true)
  end
end
