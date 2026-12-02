# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Salary slips", type: :request do
  let(:company) { create(:company) }
  let(:admin) { create(:user, current_workspace: company) }
  let(:employee) { create(:user, current_workspace: company) }
  let!(:admin_employment) { create(:employment, company:, user: admin, resigned_at: nil) }
  let!(:employment) { create(:employment, company:, user: employee, resigned_at: nil) }

  before do
    admin.add_role(:admin, company)
    employee.add_role(:employee, company)
    sign_in admin
  end

  def import_slip(employment_id: employment.id, file: nil)
    file ||= Rack::Test::UploadedFile.new(Rails.root.join("spec/support/fixtures/pdf-file.pdf"), "application/pdf")
    post "/api/v1/salary_slips", params: {
      salary_slip: { employment_id:, pay_month: "2026-09-01", source: "Payroll provider", file: }
    }
  end

  def imported_slip
    import_slip
    expect(response).to have_http_status(:created)
    SalarySlip.order(:id).last
  end

  it "queues only the confirmed assigned recipient with company and publication bound to confirmation" do
    slip = imported_slip
    body = { company_id: company.id, expected_recipient_email: employee.email }
    post "/api/v1/salary_slips/#{slip.id}/email", params: body
    expect(response).to have_http_status(:unprocessable_content)
    slip.publish!(actor: admin)
    post "/api/v1/salary_slips/#{slip.id}/email", params: body.merge(company_id: company.id + 1)
    expect(response).to have_http_status(:conflict)
    post "/api/v1/salary_slips/#{slip.id}/email", params: body.merge(expected_recipient_email: admin.email)
    expect(response).to have_http_status(:unprocessable_content)
    expect do
      post "/api/v1/salary_slips/#{slip.id}/email", params: body
    end.to have_enqueued_job(SalarySlipEmailJob).with(slip.id, admin.id, company.id, employee.email)
    expect(response).to have_http_status(:accepted)
    sign_in employee
    post "/api/v1/salary_slips/#{slip.id}/email", params: body
    expect(response).to have_http_status(:forbidden)
  end

  it "lists own published past months while excluding drafts and coworkers" do
    september = imported_slip
    september.publish!(actor: admin)
    august = imported_slip
    august.update!(pay_month: "2026-08-01")
    august.publish!(actor: admin)
    imported_slip
    import_slip(employment_id: admin_employment.id)
    SalarySlip.order(:id).last.publish!(actor: admin)
    sign_in employee
    get "/api/v1/salary_slips"
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([september.id, august.id])
    get "/api/v1/salary_slips", params: { month: "2026-08" }
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([august.id])
  end

  it "allows legacy administrator and employee memberships without joining dates with native payroll disabled" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_ENABLED").and_return("false")
    admin_employment.update_columns(joined_at: nil)
    employment.update_columns(joined_at: nil)
    slip = imported_slip
    post "/api/v1/salary_slips/#{slip.id}/publish"
    expect(response).to have_http_status(:ok)
    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    sign_in employee
    get "/api/v1/salary_slips"
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([slip.id])
  end

  [:resigned, :future_joining].each do |membership_state|
    it "denies #{membership_state} administrators even when their role is retained" do
      slip = imported_slip
      slip.publish!(actor: admin)
      attributes = case membership_state
                   when :resigned then { resigned_at: Date.yesterday }
                   when :future_joining then { joined_at: Date.tomorrow }
                   when :missing_joining then { joined_at: nil }
      end
      admin_employment.update_columns(attributes)
      expect(admin.has_role?(:admin, company)).to be(true)
      get "/api/v1/salary_slips"
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/salary_slips/#{slip.id}/download"
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/salary_slips/#{slip.id}/publish"
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/salary_slips/#{slip.id}/withdraw"
      expect(response).to have_http_status(:forbidden)
      import_slip
      expect(response).to have_http_status(:forbidden)
      expect(slip.reload.status).to eq("published")
    end
  end

  it "imports a draft without returning storage URLs or blob identifiers" do
    slip = imported_slip
    expect(slip.file).to be_attached
    expect(slip.published_at).to be_nil
    expect(response.parsed_body.fetch("salary_slip")).to include("status" => "draft", "employment_id" => employment.id)
    expect(response.body).not_to include(slip.file.blob.key, "signed_id", "active_storage")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
  end

  it "rejects malformed import objects without creating a slip or attachment" do
    ["unexpected", [{ employment_id: employment.id }]].each do |payload|
      sign_in admin
      expect do
        post "/api/v1/salary_slips", params: { salary_slip: payload }, as: :json
      end.not_to change { [SalarySlip.count, ActiveStorage::Attachment.count] }
      expect(response).to have_http_status(:bad_request)
    end
  end

  it "hides drafts from the employee and denies draft downloads" do
    slip = imported_slip
    sign_in employee
    get "/api/v1/salary_slips"
    expect(response.parsed_body.fetch("salary_slips")).to be_empty
    expect(response.parsed_body.fetch("employments")).to be_empty
    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:forbidden)
  end

  it "publishes and privately downloads approved-provider slips independently of native payroll rollout" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("MIRU_PAYROLL_ENABLED").and_return("false")
    expect(Payroll::Entitlement.enabled?(company.id)).to be(false)
    slip = imported_slip
    post "/api/v1/salary_slips/#{slip.id}/publish"
    expect(response).to have_http_status(:ok)
    sign_in employee
    get "/api/v1/salary_slips"
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([slip.id])
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/pdf")
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["Content-Disposition"]).to start_with("attachment;")
    expect(slip.audits.where(action: "download", user: employee)).to exist
    expect(slip.audits.where(action: "download", associated: company)).to exist
  end

  it "withdraws the previous revision when a corrected slip is published and retains its file" do
    previous = imported_slip
    post "/api/v1/salary_slips/#{previous.id}/publish"
    corrected = imported_slip
    post "/api/v1/salary_slips/#{corrected.id}/publish"
    expect(response).to have_http_status(:ok)
    expect(previous.reload.withdrawn_at).to be_present
    expect(previous.file).to be_attached
    expect(corrected.reload.supersedes_id).to eq(previous.id)
    expect(SalarySlip.published.where(employment:, pay_month: "2026-09-01").count).to eq(1)
    get "/api/v1/salary_slips/#{previous.id}/download"
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    sign_in employee
    get "/api/v1/salary_slips/#{previous.id}/download"
    expect(response).to have_http_status(:forbidden)
  end

  it "withdraws a published slip without deleting its original and does not republish it" do
    slip = imported_slip
    post "/api/v1/salary_slips/#{slip.id}/publish"
    post "/api/v1/salary_slips/#{slip.id}/withdraw"
    expect(response).to have_http_status(:ok)
    expect(slip.reload.file).to be_attached
    post "/api/v1/salary_slips/#{slip.id}/publish"
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "reports unavailable stored PDFs privately without recording a successful download or changing the publication" do
    slip = imported_slip
    slip.publish!(actor: admin)
    slip.file.blob.service.delete(slip.file.blob.key)
    sign_in employee

    expect do
      get "/api/v1/salary_slips/#{slip.id}/download"
    end.not_to change { slip.audits.where(action: "download").count }

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("errors" => "Document is unavailable. Please contact your workspace administrator.")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(slip.reload.status).to eq("published")
    expect(slip.file).to be_attached
  end

  %w[workspace role membership withdrawal].each do |change|
    it "withholds a salary slip after #{change} changes during storage download" do
      slip = imported_slip
      slip.publish!(actor: admin)
      other = create(:company) if change == "workspace"
      sign_in employee
      allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
        bytes = original.call(*arguments)
        case change
        when "workspace" then employee.update!(current_workspace: other)
        when "role" then employee.remove_role(:employee, company)
        when "membership" then employment.update_column(:resigned_at, Date.yesterday)
        when "withdrawal" then slip.withdraw!(actor: admin)
        end
        bytes
      end

      get "/api/v1/salary_slips/#{slip.id}/download"
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("%PDF")
      expect(slip.audits.where(action: "download")).to be_empty
    end
  end

  it "withholds a coworker's salary slip after an administrator loses admin access during storage download" do
    slip = imported_slip
    admin.add_role(:employee, company)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
      bytes = original.call(*arguments)
      admin.remove_role(:admin, company)
      bytes
    end

    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("%PDF")
    expect(slip.audits.where(action: "download")).to be_empty
  end

  %w[replaced removed].each do |change|
    it "withholds salary-slip bytes when the attachment is #{change} during storage download" do
      slip = imported_slip
      replacement = File.open(Rails.root.join("spec/support/fixtures/pdf-file.pdf")) do |io|
        ActiveStorage::Blob.create_and_upload!(io:, filename: "replacement.pdf", content_type: "application/pdf")
      end if change == "replaced"
      allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
        bytes = original.call(*arguments)
        change == "replaced" ? slip.file_attachment.update!(blob: replacement) : slip.file_attachment.destroy!
        bytes
      end

      get "/api/v1/salary_slips/#{slip.id}/download"
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("%PDF")
      expect(slip.audits.where(action: "download")).to be_empty
    end
  end

  it "reports a missing salary-slip attachment privately" do
    slip = imported_slip
    slip.file_attachment.destroy!

    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.fetch("errors")).to eq("Document is unavailable. Please contact your workspace administrator.")
    expect(slip.audits.where(action: "download")).to be_empty
  end

  it "downloads through a CLI session bound to a different workspace from the browser default" do
    slip = imported_slip
    other = create(:company)
    create(:employment, company: other, user: admin, resigned_at: nil)
    admin.add_role(:admin, other)
    admin.update!(current_workspace: other)
    sign_out admin
    _session, token = CliSession.issue_for(user: admin, company:)
    expect(admin.reload.current_workspace_id).to eq(other.id)

    get "/api/v1/salary_slips/#{slip.id}/download", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq(File.binread(Rails.root.join("spec/support/fixtures/pdf-file.pdf")))
    expect(slip.audits.where(action: "download", associated: company, user: admin)).to exist
    expect(admin.reload.current_workspace_id).to eq(other.id)
  end

  it "withholds salary-slip bytes after a CLI session is revoked during storage download" do
    slip = imported_slip
    sign_out admin
    session, token = CliSession.issue_for(user: admin, company:)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:download).and_wrap_original do |original, *arguments|
      original.call(*arguments).tap { session.revoke! }
    end

    get "/api/v1/salary_slips/#{slip.id}/download", headers: { "Authorization" => "Bearer #{token}" }
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include("%PDF")
    expect(slip.audits.where(action: "download")).to be_empty
  end

  it "links a replacement to a previously withdrawn publication without rewriting the withdrawal" do
    previous = imported_slip
    previous.publish!(actor: admin)
    previous.withdraw!(actor: admin)
    withdrawn_at = previous.reload.withdrawn_at
    replacement = imported_slip
    replacement.publish!(actor: admin)
    expect(replacement.reload.supersedes).to eq(previous)
    expect(previous.reload.withdrawn_at).to eq(withdrawn_at)
    expect(previous.file).to be_attached
  end

  it "enforces a single current publication even when a write bypasses the publication lock" do
    previous = imported_slip
    previous.publish!(actor: admin)
    corrected = imported_slip
    expect do
      SalarySlip.transaction(requires_new: true) { corrected.update_columns(published_at: Time.current) }
    end.to raise_error(ActiveRecord::RecordNotUnique)
    expect(previous.reload.status).to eq("published")
    expect(corrected.reload.status).to eq("draft")
  end

  it "keeps publication audits in the company log and allows employment deletion after a correction" do
    previous = imported_slip
    previous.publish!(actor: admin)
    corrected = imported_slip
    corrected.publish!(actor: admin)
    expect(corrected.audits.where(action: "update", associated: company)).to exist
    expect { employment.destroy! }.to change(SalarySlip, :count).by(-2)
  end

  it "denies coworkers' files and all employee mutations" do
    slip = imported_slip
    slip.publish!(actor: admin)
    coworker = create(:user, current_workspace: company)
    create(:employment, company:, user: coworker, resigned_at: nil)
    coworker.add_role(:book_keeper, company)
    sign_in coworker
    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:forbidden)
    post "/api/v1/salary_slips/#{slip.id}/withdraw"
    expect(response).to have_http_status(:forbidden)
    import_slip
    expect(response).to have_http_status(:forbidden)
  end

  it "does not allow another company to import for or download this employment" do
    slip = imported_slip
    other_company = create(:company)
    other_admin = create(:user, current_workspace: other_company)
    create(:employment, company: other_company, user: other_admin, resigned_at: nil)
    other_admin.add_role(:admin, other_company)
    sign_in other_admin
    import_slip
    expect(response).to have_http_status(:not_found)
    get "/api/v1/salary_slips/#{slip.id}/download"
    expect(response).to have_http_status(:not_found)
  end

  it "denies client-only users and discarded memberships" do
    employee.remove_role(:employee, company)
    employee.add_role(:client, company)
    sign_in employee
    get "/api/v1/salary_slips"
    expect(response).to have_http_status(:forbidden)
    employee.remove_role(:client, company)
    employee.add_role(:employee, company)
    employment.update_column(:discarded_at, Time.current)
    get "/api/v1/salary_slips"
    expect(response).not_to have_http_status(:ok)
  end

  it "rejects a non-PDF disguised by its filename and upload content type" do
    file = Tempfile.new(["not-a-slip", ".pdf"])
    file.write("<html>This is not a salary slip</html>")
    file.rewind
    expect do
      import_slip(file: Rack::Test::UploadedFile.new(file.path, "application/pdf"))
    end.not_to change(SalarySlip, :count)
    expect(response).to have_http_status(:unprocessable_entity)
  ensure
    file&.close!
  end

  it "rejects a PDF over 5 MiB" do
    file = Tempfile.new(["large-slip", ".pdf"])
    file.write("%PDF-1.4\n" + (" " * 5.megabytes))
    file.rewind
    expect do
      import_slip(file: Rack::Test::UploadedFile.new(file.path, "application/pdf"))
    end.not_to change(SalarySlip, :count)
    expect(response).to have_http_status(:unprocessable_entity)
  ensure
    file&.close!
  end

  it "rejects public attachment storage" do
    allow(ActiveStorage::Blob.service).to receive(:public?).and_return(true)
    expect { import_slip }.not_to change(SalarySlip, :count)
    expect(response).to have_http_status(422)
  end

  it "rejects blob identifiers instead of uploaded files" do
    expect { import_slip(file: "existing-blob-identifier") }.not_to change(SalarySlip, :count)
    expect(response).to have_http_status(422)
  end

  it "rejects cookie-authenticated mutations without a CSRF token" do
    controller = Api::V1::SalarySlipsController
    original = controller.allow_forgery_protection
    controller.allow_forgery_protection = true
    expect { import_slip }.not_to change(SalarySlip, :count)
    expect(response).to have_http_status(422)
  ensure
    controller.allow_forgery_protection = original
  end

  it "orders and paginates slips and rejects invalid month filters" do
    slip = imported_slip
    newer = 30.times.map do
      SalarySlip.create!(employment:, uploaded_by: admin, source: "Payroll provider",
        pay_month: "2026-10-01", file: slip.file.blob)
    end
    get "/api/v1/salary_slips"
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq(newer.reverse.map(&:id))
    expect(response.parsed_body.fetch("pagination")).to include("page" => 1, "pages" => 2)
    get "/api/v1/salary_slips", params: { page: 2 }
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([slip.id])
    get "/api/v1/salary_slips", params: { month: "2026-09" }
    expect(response.parsed_body.fetch("salary_slips").pluck("id")).to eq([slip.id])
    expect(response.parsed_body.fetch("pagination")).to include("page" => 1, "pages" => 1)
    get "/api/v1/salary_slips", params: { month: "2026-15" }
    expect(response).to have_http_status(:bad_request)
  end

  it "rejects malformed page values before conversion without returning confidential cached metadata" do
    imported_slip
    [["2"], { unexpected: "1" }, "bad", "1.5"].each do |page|
      get "/api/v1/salary_slips", params: { page: }
      expect(response).to have_http_status(400)
      expect(response.headers["Cache-Control"]).to include("private", "no-store")
    end
  end

  it "allows admins to delete salary slips in their workspace and blocks employees" do
    slip = imported_slip
    sign_in employee
    delete "/api/v1/salary_slips/#{slip.id}"
    expect(response).to have_http_status(:forbidden)
    expect(SalarySlip.exists?(slip.id)).to be(true)

    sign_in admin
    delete "/api/v1/salary_slips/#{slip.id}"
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("deleted" => true, "id" => slip.id)
    expect(SalarySlip.exists?(slip.id)).to be(false)
  end
end
