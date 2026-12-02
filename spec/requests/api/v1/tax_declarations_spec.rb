# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Tax declarations", type: :request do
  let(:company) { create(:company) }
  let(:employee) { create(:user, current_workspace: company) }
  let(:admin) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user: employee, resigned_at: nil) }
  let!(:admin_employment) { create(:employment, company:, user: admin, resigned_at: nil) }

  before do
    employee.add_role(:employee, company)
    admin.add_role(:admin, company)
    sign_in employee
  end

  def upload
    Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf")
  end

  def create_claim(**attributes)
    post "/api/v1/tax_declarations", params: { tax_declaration: {
      company_id: company.id, tax_year: "2026", category: "investment", claimed_amount: "12000.50", notes: "Investment statement",
      evidence: [upload]
    }.merge(attributes) }
  end

  def claim
    create_claim
    expect(response).to have_http_status(201)
    expect(request.filtered_parameters["tax_declaration"]).to eq("[FILTERED]")
    TaxDeclaration.order(:id).last
  end

  def submit(record)
    post "/api/v1/tax_declarations/#{record.id}/submit"
    expect(response).to have_http_status(200)
  end

  def review(record, decision: "approved", amount: "10000.25", reason: "Reviewed against evidence")
    sign_in admin
    post "/api/v1/tax_declarations/#{record.id}/review", params: {
      review: { decision:, approved_amount: amount, reason: }
    }
  end

  it "omits flat private tax fields captured by the actual rejected controller request" do
    transaction = Sentry::Transaction.new(name: "Flat tax trace privacy", sampled: true, hub: Sentry.get_current_hub)
    span = Sentry::Span.new(transaction:, op: "view.process_action.action_controller", description: "Api::V1::TaxDeclarationsController#create")
    allow(Sentry).to receive(:with_child_span).and_wrap_original do |original, **attributes, &block|
      attributes[:description] == span.description ? block.call(span) : original.call(**attributes, &block)
    end

    post "/api/v1/tax_declarations", params: {
      company_id: company.id, tax_year: "2026", category: "investment",
      claimed_amount: "456.78", notes: "Synthetic flat tax note"
    }, as: :json

    expect(response).to have_http_status(:conflict)
    expect(TaxDeclaration.count).to eq(0)
    expect(span.to_hash.dig(:data, :params)).to include("claimed_amount" => "456.78", "notes" => "Synthetic flat tax note")
    event = Sentry::TransactionEvent.new(transaction:, configuration: Sentry.configuration)
    event.spans = [span.to_hash]
    event = Sentry.configuration.before_send_transaction.call(event, {})
    expect(event.spans.first.fetch(:data)).not_to have_key(:params)
    expect(event.spans.to_json).not_to include("456.78", "Synthetic flat tax note")
  end

  it "omits request values from serialized error and transaction breadcrumbs while retaining diagnostics", :aggregate_failures do
    require "sentry/transport/dummy_transport"

    hub = Sentry.get_main_hub
    original_client = hub.current_client
    raw_breadcrumbs = []
    raw_sql_spans = []
    transport_class = Class.new(Sentry::DummyTransport) do
      attr_reader :serialized

      def initialize(*)
        super
        @serialized = []
      end

      def send_event(event)
        @serialized << { type: event.class.name, payload: JSON.parse(event.to_hash.to_json) }
        super
      end
    end
    configuration = Sentry::Configuration.new
    configuration.dsn = "https://synthetic@sentry.example.test/1"
    configuration.environment = Rails.env.to_s
    configuration.enabled_environments = [Rails.env.to_s]
    configuration.traces_sample_rate = 1.0
    configuration.auto_session_tracking = false
    configuration.background_worker_threads = 0
    configuration.send_default_pii = original_client.configuration.send_default_pii
    expect(configuration.send_default_pii).to be(false)
    configuration.transport.transport_class = transport_class
    configuration.before_send = original_client.configuration.before_send
    configuration.before_send_transaction = original_client.configuration.before_send_transaction
    client = Sentry::Client.new(configuration)
    hub.bind_client(client)
    allow(Sentry::Rails::Breadcrumb::ActiveSupportLogger).to receive(:add).and_wrap_original do |original, *arguments|
      result = original.call(*arguments)
      if arguments.first == "process_action.action_controller" && arguments.last[:controller] == "Api::V1::TaxDeclarationsController"
        Sentry.add_breadcrumb(Sentry::Breadcrumb.new(category: "custom", data: {
          "params" => { notes: "Synthetic custom params" }.to_json,
          "path" => "/custom?notes=SyntheticCustomQuery", "method" => "GET", "status" => 200,
          "url" => "https://example.test/custom?notes=SyntheticUrlQuery",
          "sql" => "SELECT 'SyntheticCustomSql'"
        }.freeze))
        ActiveRecord::Base.connection.select_value("SELECT 'SyntheticSqlLiteral'::text", "Privacy probe")
        Sentry.with_child_span(op: "db.sql.active_record", description: "SELECT 'SyntheticSqlSpan'::text") do |span|
          raw_sql_spans << span.to_hash
        end
        ActiveSupport::Notifications.instrument("redirect_to.action_controller",
          status: 303, location: "https://example.test/return?notes=SyntheticRedirectQuery")
        raw_breadcrumbs << Sentry.get_current_scope.breadcrumbs.to_hash.to_json
        Sentry.capture_exception(RuntimeError.new("Synthetic private action exception"))
      end
      result
    end

    [false, true].each do |query|
      client.transport.serialized.clear
      marker = query ? "SyntheticQueryNote" : "SyntheticBodyNote"
      path = "/api/v1/tax_declarations#{"?notes=#{marker}" if query}"
      params = { company_id: company.id, tax_year: "2026", category: "investment", claimed_amount: "456.78" }
      params[:notes] = marker unless query
      post path, params:, as: :json

      expect(response).to have_http_status(:conflict)
      expect(TaxDeclaration.count).to eq(0)
      expect(request.filtered_parameters).to include("notes" => "[FILTERED]")
      expect(raw_breadcrumbs.last).not_to include(marker)
      expect(raw_breadcrumbs.last).to include("Synthetic custom params", "SyntheticCustomQuery",
        "SyntheticUrlQuery", "SyntheticCustomSql", "SyntheticSqlLiteral", "SyntheticRedirectQuery")
      expect(raw_sql_spans.last).to include(op: "db.sql.active_record", description: "SELECT 'SyntheticSqlSpan'::text")
      expect(client.transport.serialized.map { |item| item.fetch(:type) }).to eq(["Sentry::ErrorEvent", "Sentry::TransactionEvent"])
      client.transport.serialized.each do |item|
        serialized = item.fetch(:payload)
        crumbs = serialized.fetch("breadcrumbs").fetch("values")
        controller = crumbs.find { |crumb| crumb["category"] == "process_action.action_controller" }
        expect(controller.fetch("data")).to include("method" => "POST", "path" => "/api/v1/tax_declarations", "status" => 409)
        custom = crumbs.find { |crumb| crumb["category"] == "custom" }
        expect(custom.fetch("data")).to eq("path" => "/custom", "method" => "GET", "status" => 200,
          "url" => "https://example.test/custom")
        sql = crumbs.find { |crumb| crumb["category"] == "sql.active_record" && crumb.dig("data", "name") == "Privacy probe" }
        expect(sql.fetch("data")).to include("name" => "Privacy probe")
        expect(sql.fetch("data")).not_to have_key("sql")
        redirect = crumbs.find { |crumb| crumb["category"] == "redirect_to.action_controller" }
        expect(redirect.fetch("data")).to eq("status" => 303, "location" => "https://example.test/return")
        if item.fetch(:type) == "Sentry::TransactionEvent"
          sql_spans = serialized.fetch("spans").select { |span| span["op"] == "db.sql.active_record" }
          expect(sql_spans).not_to be_empty
          sql_spans.each do |span|
            expect(span["description"]).to be_nil
            expect(span).to include("start_timestamp", "timestamp")
          end
        end
        expect(serialized.to_json).not_to include(marker, "Synthetic custom params", "SyntheticCustomQuery", "456.78",
          "SyntheticUrlQuery", "SyntheticCustomSql", "SyntheticSqlLiteral", "SyntheticRedirectQuery", "SyntheticSqlSpan")
      end
    end
  ensure
    hub&.bind_client(original_client) if original_client
    Sentry.clone_hub_to_current_thread
  end

  [:resigned, :future_joining].each do |membership_state|
    it "denies #{membership_state} reviewers access to coworkers' tax evidence" do
      record = claim
      submit(record)
      attributes = case membership_state
                   when :resigned then { resigned_at: Date.yesterday }
                   when :future_joining then { joined_at: Date.tomorrow }
      end
      admin_employment.update_columns(attributes)
      sign_in admin
      get "/api/v1/tax_declarations"
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/tax_declarations/#{record.id}"
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/tax_declarations/#{record.id}/evidence/#{record.evidence.first.id}"
      expect(response).to have_http_status(:forbidden)
      review(record)
      expect(response).to have_http_status(:forbidden)
      create_claim
      expect(response).to have_http_status(:forbidden)
      expect(record.reload.status).to eq("submitted")
    end
  end

  it "allows active employees and admins without a joining date to use tax declarations" do
    employment.update_columns(joined_at: nil)
    admin_employment.update_columns(joined_at: nil)

    sign_in employee
    get "/api/v1/tax_declarations"
    expect(response).to have_http_status(:ok)
    create_claim
    expect(response).to have_http_status(:created)

    sign_in admin
    get "/api/v1/tax_declarations"
    expect(response).to have_http_status(:ok)
  end

  it "creates an own draft with private evidence and decimal INR amounts without trusting owner/state parameters" do
    create_claim(employment_id: admin_employment.id, status: "approved", approved_amount: "12000.50")
    expect(response).to have_http_status(201)
    record = TaxDeclaration.last
    expect(record.employment).to eq(employment)
    expect(record.status).to eq("draft")
    expect(record.approved_amount).to be_nil
    expect(record.claimed_amount).to eq(BigDecimal("12000.50"))
    expect(response.body).not_to include(record.evidence.first.blob.key, "signed_id", "active_storage")
    expect(record.audits.last.audited_changes.to_s).not_to include("Investment statement", "12000.50")
  end

  it "rejects malformed declaration objects without creating a claim or attachment" do
    ["unexpected", [{ company_id: company.id }]].each do |payload|
      sign_in employee
      expect do
        post "/api/v1/tax_declarations", params: { tax_declaration: payload }, as: :json
      end.not_to change { [TaxDeclaration.count, ActiveStorage::Attachment.count] }
      expect(response).to have_http_status(:bad_request)
    end
  end

  it "rejects malformed review objects without changing the submitted claim or its audit" do
    record = claim
    submit(record)
    ["unexpected", [{ decision: "approved", approved_amount: "12000.50" }]].each do |payload|
      sign_in admin
      expect do
        post "/api/v1/tax_declarations/#{record.id}/review", params: { review: payload }, as: :json
      end.not_to change { [record.reload.attributes, record.audits.count] }
      expect(response).to have_http_status(:bad_request)
    end
  end

  it "submits, reviews and downloads the owner's proof through an authenticated no-store response" do
    record = claim
    submit(record)
    review(record)
    expect(response).to have_http_status(200)
    expect(request.filtered_parameters.dig("review", "reason")).to eq("[FILTERED]")
    expect(record.reload).to have_attributes(status: "approved", approved_amount: BigDecimal("10000.25"), reviewed_by: admin)
    get "/api/v1/tax_declarations/#{record.id}/evidence/#{record.evidence.first.id}"
    expect(response).to have_http_status(200)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    sign_in employee
    get "/api/v1/tax_declarations/#{record.id}/evidence/#{record.evidence.first.id}"
    expect(response).to have_http_status(200)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(record.audits.where(action: "download", associated: company, user: employee)).to exist
  end

  it "requires evidence to submit but permits estimates as drafts" do
    create_claim(evidence: [])
    expect(response).to have_http_status(201)
    record = TaxDeclaration.last
    post "/api/v1/tax_declarations/#{record.id}/submit"
    expect(response).to have_http_status(422)
    expect(record.reload.status).to eq("draft")
  end

  it "reports unavailable proof privately without recording a successful download or removing its history" do
    record = claim
    file = record.evidence.first
    file.blob.service.delete(file.blob.key)

    expect do
      get "/api/v1/tax_declarations/#{record.id}/evidence/#{file.id}"
    end.not_to change { record.audits.where(action: "download").count }

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("errors" => "Document is unavailable. Please contact your workspace administrator.")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(record.reload.status).to eq("draft")
    expect(record.evidence.count).to eq(1)
  end

  it "refuses an upload intended for another workspace after a workspace switch" do
    other = create(:company)
    create(:employment, company: other, user: employee, resigned_at: nil)
    employee.add_role(:employee, other)
    employee.update!(current_workspace: other)
    create_claim
    expect(response).to have_http_status(409)
    expect(TaxDeclaration.count).to eq(0)
  end

  %w[workspace role membership].each do |change|
    it "withholds tax evidence after #{change} changes during storage download" do
      record = claim
      file_id = record.evidence.first.id
      admin.add_role(:employee, company)
      other = create(:company) if change == "workspace"
      sign_in admin
      allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
        bytes = original.call(*arguments)
        case change
        when "workspace" then admin.update!(current_workspace: other)
        when "role" then admin.remove_role(:admin, company)
        when "membership" then admin_employment.update_column(:resigned_at, Date.yesterday)
        end
        bytes
      end

      get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}"
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("%PDF")
      expect(record.audits.where(action: "download")).to be_empty
    end
  end

  %w[replaced removed].each do |change|
    it "withholds tax-evidence bytes when the attachment is #{change} during storage download" do
      record = claim
      file_id = record.evidence.first.id
      replacement = File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")) do |io|
        ActiveStorage::Blob.create_and_upload!(io:, filename: "replacement.pdf", content_type: "application/pdf")
      end if change == "replaced"
      allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
        bytes = original.call(*arguments)
        attachment = record.evidence_attachments.find(file_id)
        change == "replaced" ? attachment.update!(blob: replacement) : attachment.destroy!
        bytes
      end

      get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}"
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("%PDF")
      expect(record.audits.where(action: "download")).to be_empty
    end
  end

  it "withholds tax-evidence bytes after a CLI session is revoked during storage download" do
    record = claim
    file_id = record.evidence.first.id
    sign_out employee
    session, token = CliSession.issue_for(user: employee, company:)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { session.revoke! }
    end

    get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("%PDF")
    expect(record.audits.where(action: "download")).to be_empty
  end

  it "downloads tax evidence through an active CLI session in the current workspace" do
    record = claim
    file_id = record.evidence.first.id
    sign_out employee
    _session, token = CliSession.issue_for(user: employee, company:)

    get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    expect(record.audits.where(action: "download", associated: company, user: employee)).to exist
  end

  it "withholds a coworker's tax evidence after a CLI administrator becomes an employee during storage download" do
    record = claim
    file_id = record.evidence.first.id
    admin.add_role(:employee, company)
    sign_out employee
    _session, token = CliSession.issue_for(user: admin, company:)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { admin.remove_role(:admin, company) }
    end

    get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("%PDF")
    expect(record.audits.where(action: "download")).to be_empty
  end

  it "retains the persisted-workspace tax policy after a CLI reader switches workspaces during storage download" do
    record = claim
    file_id = record.evidence.first.id
    other = create(:company)
    create(:employment, company: other, user: employee, resigned_at: nil)
    employee.add_role(:employee, other)
    sign_out employee
    _session, token = CliSession.issue_for(user: employee, company:)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { employee.update!(current_workspace: other) }
    end

    get "/api/v1/tax_declarations/#{record.id}/evidence/#{file_id}", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("%PDF")
    expect(record.audits.where(action: "download")).to be_empty
    expect(employee.reload.current_workspace_id).to eq(other.id)
  end

  it "rejects invalid decimal precision, syntax, nonpositive and excessive amounts, years and categories" do
    ["1.001", "NaN", "1e3", "-1", "0", "10000000000", "1.00junk"].each do |amount|
      create_claim(claimed_amount: amount)
      expect(response).to have_http_status(422), amount
    end
    create_claim(tax_year: "2024")
    expect(response).to have_http_status(422)
    create_claim(category: "invented_automatic_tax_benefit")
    expect(response).to have_http_status(422)
    create_claim(category: "other", notes: "")
    expect(response).to have_http_status(422)
    expect(TaxDeclaration.count).to eq(0)
  end

  it "rejects arbitrary blob IDs, disguised, oversized, too many and publicly stored evidence" do
    create_claim(evidence: ["signed-blob-id"])
    expect(response).to have_http_status(422)
    file = Tempfile.new(["disguised", ".pdf"])
    file.write("<html>not evidence</html>")
    file.rewind
    create_claim(evidence: [Rack::Test::UploadedFile.new(file.path, "application/pdf")])
    expect(response).to have_http_status(422)
    file.rewind
    file.truncate(0)
    file.write("%PDF-1.4\n" + " " * 5.megabytes)
    file.rewind
    create_claim(evidence: [Rack::Test::UploadedFile.new(file.path, "application/pdf")])
    expect(response).to have_http_status(422)
    create_claim(evidence: Array.new(6) { upload })
    expect(response).to have_http_status(422)
    allow(ActiveStorage::Blob.service).to receive(:public?).and_return(true)
    create_claim
    expect(response).to have_http_status(422)
    expect(TaxDeclaration.count).to eq(0)
  ensure
    file&.close!
  end

  it "denies coworkers, clients, discarded members and cross-company reads or evidence access" do
    record = claim
    coworker = create(:user, current_workspace: company)
    membership = create(:employment, company:, user: coworker, resigned_at: nil)
    coworker.add_role(:book_keeper, company)
    sign_in coworker
    get "/api/v1/tax_declarations"
    expect(response.parsed_body.fetch("tax_declarations")).to be_empty
    get "/api/v1/tax_declarations/#{record.id}"
    expect(response).to have_http_status(403)
    get "/api/v1/tax_declarations/#{record.id}/evidence/#{record.evidence.first.id}"
    expect(response).to have_http_status(403)
    post "/api/v1/tax_declarations/#{record.id}/withdraw"
    expect(response).to have_http_status(403)
    coworker.remove_role(:book_keeper, company)
    coworker.add_role(:client, company)
    get "/api/v1/tax_declarations"
    expect(response).to have_http_status(403)
    coworker.add_role(:employee, company)
    membership.discard!
    get "/api/v1/tax_declarations"
    expect(response).not_to have_http_status(200)
    other = create(:company)
    admin.update!(current_workspace: other)
    create(:employment, company: other, user: admin, resigned_at: nil)
    admin.add_role(:admin, other)
    sign_in admin
    get "/api/v1/tax_declarations/#{record.id}"
    expect(response).to have_http_status(404)
  end

  it "rejects self-review and reviewing draft, withdrawn or already reviewed records" do
    sign_in admin
    record = claim
    submit(record)
    review(record)
    expect(response).to have_http_status(403)
    sign_in employee
    record = claim
    review(record)
    expect(response).to have_http_status(422)
    sign_in employee
    submit(record)
    review(record)
    expect(response).to have_http_status(200)
    review(record, decision: "rejected")
    expect(response).to have_http_status(422)
    sign_in employee
    post "/api/v1/tax_declarations/#{record.id}/withdraw"
    expect(response).to have_http_status(200)
    review(record)
    expect(response).to have_http_status(422)
  end

  it "does not let reviewers withdraw a coworker's declaration" do
    record = claim
    submit(record)
    sign_in admin
    post "/api/v1/tax_declarations/#{record.id}/withdraw"
    expect(response).to have_http_status(403)
    expect(record.reload.status).to eq("submitted")
  end

  it "validates review decisions, amount ceiling and reason without changing the submitted claim" do
    record = claim
    submit(record)
    [{ amount: "12000.51" }, { amount: "2.001" }, { amount: "0" }, { amount: "" }, { reason: "" }, { decision: "paid" }].each do |params|
      review(record, **params)
      expect(response).to have_http_status(422)
      expect(record.reload.status).to eq("submitted")
    end
    review(record, decision: "needs_information", amount: "", reason: "Provide the payment receipt")
    expect(response).to have_http_status(200)
    expect(record.reload.approved_amount).to be_nil
  end

  it "retains immutable reviewed history while a correction is pending and replaces approval atomically" do
    original = claim
    submit(original)
    review(original)
    sign_in employee
    create_claim(supersedes_id: original.id, reuse_evidence: "true", evidence: [], claimed_amount: "13000.00")
    expect(response).to have_http_status(201)
    revision = TaxDeclaration.last
    expect(revision.evidence.first.blob_id).to eq(original.evidence.first.blob_id)
    expect(original.reload.status).to eq("approved")
    expect(original.claimed_amount).to eq(BigDecimal("12000.50"))
    create_claim(supersedes_id: original.id)
    expect(response).to have_http_status(422)
    submit(revision)
    review(revision, amount: "11000")
    expect(response).to have_http_status(200)
    expect(original.reload.status).to eq("withdrawn")
    expect(original.evidence).to be_attached
    expect(original.approved_amount).to eq(BigDecimal("10000.25"))
    expect(revision.reload.status).to eq("approved")
    expect { employment.destroy! }.to change(TaxDeclaration, :count).by(-2)
  end

  it "prevents changing year or category on a revision or revising another employee's claim" do
    original = claim
    create_claim(supersedes_id: original.id, tax_year: "2025")
    expect(response).to have_http_status(422)
    create_claim(supersedes_id: original.id, category: "housing_interest")
    expect(response).to have_http_status(422)
    sign_in admin
    create_claim(supersedes_id: original.id)
    expect(response).to have_http_status(403)
  end

  it "retains the original approval through an information request and replaces it after the next correction" do
    original = claim
    submit(original)
    review(original)
    sign_in employee
    create_claim(supersedes_id: original.id, evidence: [], reuse_evidence: "true")
    correction = TaxDeclaration.last
    submit(correction)
    review(correction, decision: "needs_information", reason: "Please clarify the payment date")
    expect(original.reload.status).to eq("approved")
    sign_in employee
    create_claim(supersedes_id: correction.id, evidence: [], reuse_evidence: "true")
    final = TaxDeclaration.last
    submit(final)
    review(final)
    expect(response).to have_http_status(200)
    expect(original.reload.status).to eq("withdrawn")
    expect(correction.reload.status).to eq("needs_information")
    expect(final.reload.status).to eq("approved")
  end

  it "paginates newest first, filters year and provides no employee directory or automatic tax calculation" do
    first = claim
    30.times { create_claim(tax_year: "2025", evidence: []) }
    get "/api/v1/tax_declarations", params: { tax_year: "2025", page: "1" }
    expect(response.parsed_body.fetch("tax_declarations").size).to eq(30)
    expect(response.parsed_body.fetch("tax_declarations").pluck("id")).to eq(TaxDeclaration.where(tax_year: 2025).order(id: :desc).pluck(:id))
    get "/api/v1/tax_declarations", params: { page: "2" }
    expect(response.parsed_body.fetch("tax_declarations").pluck("id")).to eq([first.id])
    expect(response.parsed_body.fetch("calculation_enabled")).to eq(false)
    expect(response.parsed_body).not_to have_key("employments")
    get "/api/v1/tax_declarations", params: { tax_year: "2026bad" }
    expect(response).to have_http_status(400)
    get "/api/v1/tax_declarations", params: { page: { unexpected: "1" } }
    expect(response).to have_http_status(400)
  end

  it "protects cookie-authenticated writes against CSRF" do
    controller = Api::V1::TaxDeclarationsController
    original = controller.allow_forgery_protection
    controller.allow_forgery_protection = true
    create_claim
    expect(response).to have_http_status(422)
    expect(TaxDeclaration.count).to eq(0)
  ensure
    controller.allow_forgery_protection = original
  end

  it "does not repeat workspace membership checks for each declaration in the archive" do
    membership_checks = lambda do
      checks = []
      listener = ->(*args) { checks << args.last[:sql] if args.last[:sql].include?('SELECT 1 AS one FROM "employments"') }
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { get "/api/v1/tax_declarations" }
      expect(response).to have_http_status(:ok)
      checks.size
    end
    employment.tax_declarations.create!(tax_year: 2026, category: "investment", claimed_amount: 100)
    sign_in admin
    single_record_checks = membership_checks.call
    expect(single_record_checks).to be_positive
    5.times { employment.tax_declarations.create!(tax_year: 2026, category: "investment", claimed_amount: 100) }
    expect(membership_checks.call).to be <= single_record_checks
    expect(response.parsed_body.fetch("tax_declarations").size).to eq(6)
  end

  it "keeps archive action flags consistent with record policies for owners, reviewers and corrected records" do
    [employment, admin_employment].each do |membership|
      TaxDeclaration::STATUSES.each do |status|
        membership.tax_declarations.create!(tax_year: 2026, category: "investment", claimed_amount: 100,
          status:, approved_amount: status == "approved" ? 100 : nil)
      end
    end
    original = employment.tax_declarations.find_by!(status: "approved")
    employment.tax_declarations.create!(tax_year: 2026, category: "investment", claimed_amount: 100, supersedes: original)

    [admin, employee].each do |actor|
      sign_in actor
      get "/api/v1/tax_declarations"
      expect(response).to have_http_status(:ok)
      response.parsed_body.fetch("tax_declarations").each do |item|
        record = TaxDeclaration.find(item.fetch("id"))
        authorization = TaxDeclarationPolicy.new(actor, record)
        expect(item.slice("can_submit", "can_review", "can_revise", "can_withdraw")).to eq(
          "can_submit" => authorization.submit? && record.status == "draft" && record.corrections.empty?,
          "can_review" => authorization.review? && record.status == "submitted" && record.corrections.empty?,
          "can_revise" => authorization.revise? && record.corrections.empty?,
          "can_withdraw" => authorization.withdraw? && record.status != "withdrawn")
      end
    end
  end
end
