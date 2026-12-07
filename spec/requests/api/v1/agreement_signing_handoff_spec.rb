# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Prepare a saved agreement for signing", type: :request do
  include SignatureRequestFixtures

  let(:company) { create(:company) }
  let(:admin) { create(:user, current_workspace: company) }
  let(:client) { create(:client, company:) }
  let(:agreement) do
    master = AgreementTemplate.create!(company:, created_by: admin, title: "Synthetic master", kind: "client",
      document: { type: "doc", content: [{ type: "paragraph" }] }, fields: [])
    master.build_agreement(created_by: admin, client:, title: "Synthetic agreement", field_values: {}).tap(&:save!)
  end
  let(:version) { agreement.lock_version }
  let(:pdf_bytes) { Rails.root.join("docs/qa/generic-document-signing-2462/qa-main.pdf").binread }
  let(:snapshot) do
    Struct.new(:company_id, :agreement_id, :lock_version, :bytes, :sha256).new(company.id, agreement.id, version,
      pdf_bytes, Digest::SHA256.hexdigest(pdf_bytes))
  end
  let(:renderer) { instance_double(Agreements::SignablePdf, process: snapshot) }

  before do
    create(:employment, company:, user: admin, resigned_at: nil)
    admin.add_role(:owner, company)
    sign_in admin
    allow(Agreements::SignablePdf).to receive(:new).and_return(renderer)
  end

  def prepare(**attributes)
    post "/api/v1/signature_requests/from_agreement", params: {
      signature_request: { company_id: company.id, agreement_id: agreement.id, lock_version: version }.merge(attributes)
    }, as: :json
  end

  def replace_sources(record, mode: nil, files: nil)
    attributes = { company_id: company.id, lock_version: record.lock_version }
    attributes[:source_mode] = mode if mode
    files ||= [Rack::Test::UploadedFile.new(Rails.root.join("docs/qa/generic-document-signing-2462/qa-addendum.pdf"), "application/pdf")]
    payload = { signature_request: attributes.to_json }
    payload[:files] = files if files.any?
    post "/api/v1/signature_requests/#{record.id}/sources", params: payload
  end

  it "pins exact private PDF bytes to the saved version and replays without rendering again" do
    expect { prepare }.to change(SignatureRequest, :count).by(1)
    expect(response).to have_http_status(:created)
    record = SignatureRequest.sole
    revision = record.current_revision
    expect(record).to have_attributes(company:, client:, created_by: admin)
    expect(revision).to have_attributes(status: "draft", approved_at: nil, recipients: [], fields: [])
    expect(revision.documents.first).to include("sha256" => snapshot.sha256,
      "agreement_source" => { "id" => agreement.id, "lock_version" => version })
    expect(revision.originals.first.blob.service).not_to be_public
    expect(revision.originals.first.download).to eq(pdf_bytes)
    expect(response.body).not_to include("blob_id", "signed_id")
    expect(response.headers["Cache-Control"]).to include("private", "no-store")

    agreement.update!(title: "Newer private edits")
    expect { prepare }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("signature_request", "id")).to eq(record.id)
    expect(Agreements::SignablePdf).to have_received(:new).once
    expect(revision.originals.first.download).to eq(pdf_bytes)
  end

  it "reserves saved-source replay keys for trusted agreement preparation" do
    prepare
    key = SignatureRequest.sole.creation_key
    expect do
      post "/api/v1/signature_requests", params: {
        signature_request: { company_id: company.id, title: "Different upload", creation_key: key }.to_json,
        files: [Rack::Test::UploadedFile.new(Rails.root.join("docs/qa/generic-document-signing-2462/qa-main.pdf"), "application/pdf")]
      }
    end.not_to change(SignatureRequest, :count)
    expect(response).to have_http_status(:bad_request)
  end

  it "checks workspace and version before rendering" do
    expect { prepare(company_id: create(:company).id) }.not_to change(SignatureRequest, :count)
    expect(response).to have_http_status(:conflict)
    expect { prepare(lock_version: version + 1) }.not_to change(SignatureRequest, :count)
    expect(response).to have_http_status(:conflict)
    expect(Agreements::SignablePdf).not_to have_received(:new)
  end

  it "keeps the saved source fixed through signing edits and agreement replay" do
    prepare
    record = SignatureRequest.sole
    recipient = { id: "signer", name: "Synthetic Signer", email: "signer@example.test", role: "signer" }
    field = { id: "signature", document_id: record.current_revision.documents.sole.fetch("key"), recipient_id: "signer",
      page: 1, type: "signature", label: "Signature", required: true, read_only: false, x: 10, y: 70, width: 30, height: 10 }
    patch "/api/v1/signature_requests/#{record.id}", params: { signature_request: {
      company_id: company.id, lock_version: record.lock_version, recipients: [recipient], fields: [field]
    } }, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("signature_request", "agreement_backed")).to be(true)
    current = record.reload.current_revision
    expect(current).to have_attributes(recipients: [recipient.stringify_keys], fields: [field.stringify_keys])

    expect { replace_sources(record) }.not_to change { [SignatureRequestRevision.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:conflict)
    expect(record.reload.current_revision.content_digest).to eq(current.content_digest)
    expect(current.originals.sole.download).to eq(pdf_bytes)
    prepare
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("signature_request", "agreement_backed")).to be(true)
    expect(response.parsed_body.dig("signature_request", "revision", "documents").sole)
      .to include("sha256" => snapshot.sha256, "agreement_source" => { "id" => agreement.id, "lock_version" => version })
    post "/api/v1/signature_requests/#{record.id}/review/approval", params: {
      signature_request: signature_context(record).merge(approval_source: "manual", approval_note: "Reviewed the original PDF.")
    }, as: :json
    expect(response).to have_http_status(:ok)
    expect(record.reload.current_revision.status).to eq("approved")
  end

  it "reviews an addendum with the exact agreement and resets approval when removing it" do
    prepare
    record = SignatureRequest.sole
    original = record.current_revision
    expect { replace_sources(record, mode: "supplements") }.to change(ActiveStorage::Blob, :count).by(1)
    expect(response).to have_http_status(:ok)
    current = record.reload.current_revision
    primary, addendum = current.documents
    expect(primary).to eq(original.documents.sole)
    expect(current.originals.blobs.find(primary.fetch("blob_id")).download).to eq(pdf_bytes)
    expect(addendum).to include("filename" => "qa-addendum.pdf")
    expect(addendum).not_to have_key("agreement_source")
    expect(current.originals.blobs.find(addendum.fetch("blob_id")).download)
      .to eq(Rails.root.join("docs/qa/generic-document-signing-2462/qa-addendum.pdf").binread)

    recipient = { id: "signer", name: "Synthetic Signer", email: "signer@example.test", role: "signer" }
    primary_field = { id: "signature", document_id: primary.fetch("key"), recipient_id: "signer", page: 1,
      type: "signature", label: "Signature", required: true, read_only: false, x: 10, y: 70, width: 30, height: 10 }
    addendum_field = primary_field.merge(id: "addendum-signature", document_id: addendum.fetch("key"))
    patch "/api/v1/signature_requests/#{record.id}", params: { signature_request: {
      company_id: company.id, lock_version: record.lock_version, recipients: [recipient], fields: [primary_field, addendum_field]
    } }, as: :json
    expect(response).to have_http_status(:ok)

    record.reload
    post "/api/v1/signature_requests/#{record.id}/review/approval", params: {
      signature_request: signature_context(record).merge(approval_source: "manual", approval_note: "Reviewed the entire package.")
    }, as: :json
    expect(response).to have_http_status(:ok)
    previous = record.reload.current_revision
    expect(previous).to have_attributes(status: "approved", approval_digest: previous.content_digest)

    expect { replace_sources(record, mode: "supplements", files: []) }.not_to change(SignatureRequestRevision, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(record.reload.current_revision).to eq(previous)

    expect { replace_sources(record, mode: "remove_supplements", files: []) }.not_to change(ActiveStorage::Blob, :count)
    expect(response).to have_http_status(:ok)
    current = record.reload.current_revision
    expect(current).to have_attributes(status: "draft", approved_at: nil, approval_digest: nil,
      documents: [primary], recipients: [recipient.stringify_keys], fields: [primary_field.stringify_keys])
    expect(current.content_digest).not_to eq(previous.content_digest)
    expect(previous.reload).to have_attributes(status: "approved", documents: [primary, addendum])
    expect(previous.originals.blobs.find(addendum.fetch("blob_id"))).to be_persisted
    prepare
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("signature_request", "revision", "id")).to eq(current.id)
  end

  it "uses the original provenance when an older replacement already removed the current source binding" do
    prepare
    record = SignatureRequest.sole
    original = record.current_revision
    addendum = Rails.root.join("docs/qa/generic-document-signing-2462/qa-addendum.pdf")
    file = Rack::Test::UploadedFile.new(addendum, "application/pdf")
    upload = Signatures::Upload.new([
      ActionDispatch::Http::UploadedFile.new(tempfile: file.tempfile, filename: "legacy-replacement.pdf", type: "application/pdf")
    ])
    documents, blobs = upload.persist!
    recipients = [{ id: "signer", name: "Synthetic Signer", email: "signer@example.test", role: "signer" }]
    fields = [{ id: "signature", document_id: documents.sole.fetch("key"), recipient_id: "signer", page: 1,
      type: "signature", label: "Signature", required: true, read_only: false, x: 10, y: 70, width: 30, height: 10 }]
    legacy = record.signature_revisions.new(number: 2, created_by: admin, title: record.title, recipients:, fields:, documents:)
    legacy.originals = blobs
    legacy.save!
    record.update!(current_revision: legacy)
    expect(legacy.documents.sole.fetch("sha256")).not_to eq(original.documents.sole.fetch("sha256"))

    expect { replace_sources(record) }.not_to change { [SignatureRequestRevision.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:conflict)
    expect { replace_sources(record, mode: "supplements") }.not_to change { [SignatureRequestRevision.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:conflict)
    expect { prepare }.not_to change { [SignatureRequest.count, SignatureRequestRevision.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body).to eq("errors" => "This signing draft no longer matches the saved agreement source.")
    expect(record.reload.current_revision_id).to eq(legacy.id)
    expect(original.originals.sole.download).to eq(pdf_bytes)
    expect(legacy.originals.sole.download).to eq(addendum.binread)

    expect(legacy.ready_errors).to be_empty
    post "/api/v1/signature_requests/#{record.id}/review/approval", params: {
      signature_request: signature_context(record).merge(approval_source: "manual", approval_note: "Previously accepted substitute.")
    }, as: :json
    expect(response).to have_http_status(:conflict)
    expect(legacy.reload.status).to eq("draft")

    legacy.update!(status: "approved", approved_by: admin, approved_at: Time.current, approval_source: "manual",
      approval_digest: legacy.content_digest, approval_note: "Approval persisted by the earlier workflow.")
    operations_path = "/api/v1/signature_requests/#{record.id}/operations"
    post operations_path, params: { signature_request: signature_context(record).merge(kind: "send") }, as: :json
    expect(response).to have_http_status(:conflict)
    expect(SignatureOperation.count).to be_zero

    operation = legacy.signature_operations.create!(requested_by: admin, kind: "send")
    legacy.update!(status: "sending", operation_id: operation.key, send_started_at: Time.current)
    post operations_path, params: { signature_request: signature_context(record).merge(kind: "cancel") }, as: :json
    expect(response).to have_http_status(:accepted)
    expect_any_instance_of(SignatureRequestRevision).not_to receive(:original_bytes)
    expect(Signatures::DocumensoClient).not_to receive(:new)
    SignatureDeliveryJob.perform_now(operation.id)
    expect(operation.reload).to have_attributes(state: "failed", phase: "preparing", error_code: "approval_changed")
    expect(legacy.reload).to have_attributes(status: "cancelled", provider_envelope_id: nil)
  end

  it "rejects supplements beyond the package limit without persisting new blobs" do
    prepare
    record = SignatureRequest.sole
    addendum = Rails.root.join("docs/qa/generic-document-signing-2462/qa-addendum.pdf")
    files = Array.new(10) { Rack::Test::UploadedFile.new(addendum, "application/pdf") }

    expect { replace_sources(record, mode: "supplements", files:) }
      .not_to change { [SignatureRequestRevision.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch("errors")).to include("10 PDFs")
  end

  it "sends the approved original and addendum together in order to the signing provider" do
    prepare
    record = SignatureRequest.sole
    replace_sources(record, mode: "supplements")
    expect(response).to have_http_status(:ok)
    primary, addendum = record.reload.current_revision.documents
    recipient = { id: "signer", name: "Synthetic Signer", email: "signer@example.test", role: "signer" }
    fields = [primary, addendum].each_with_index.map do |document, index|
      { id: "signature-#{index}", document_id: document.fetch("key"), recipient_id: "signer", page: 1, type: "signature",
        label: "Signature", required: true, read_only: false, x: 10, y: 70, width: 30, height: 10 }
    end
    patch "/api/v1/signature_requests/#{record.id}", params: { signature_request: {
      company_id: company.id, lock_version: record.lock_version, recipients: [recipient], fields:
    } }, as: :json
    expect(response).to have_http_status(:ok)
    post "/api/v1/signature_requests/#{record.id}/review/approval", params: {
      signature_request: signature_context(record).merge(approval_source: "manual", approval_note: "Approved both PDFs.")
    }, as: :json
    expect(response).to have_http_status(:ok)

    origin = "https://signing.example.test"
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("DOCUMENSO_ORIGIN").and_return(origin)
    SignatureConnection.create!(company:, created_by: admin, provider_origin: origin, api_key: "synthetic_key")
    provider = instance_double(Signatures::DocumensoClient, origin:)
    allow(Signatures::DocumensoClient).to receive(:new).and_return(provider)
    post "/api/v1/signature_requests/#{record.id}/operations", params: {
      signature_request: signature_context(record).merge(kind: "send")
    }, as: :json
    expect(response).to have_http_status(:accepted)
    operation = SignatureOperation.find(response.parsed_body.dig("operation", "id"))
    revision = operation.revision
    addendum_bytes = Rails.root.join("docs/qa/generic-document-signing-2462/qa-addendum.pdf").binread

    allow(provider).to receive(:create).with(payload: hash_including("externalId" => operation.key), files: [pdf_bytes, addendum_bytes])
      .and_return("id" => "envelope_synthetic_addenda")
    allow(provider).to receive(:original).with("item_0").and_return(pdf_bytes)
    allow(provider).to receive(:original).with("item_1").and_return(addendum_bytes)
    distributed = false
    allow(provider).to receive(:distribute).with("envelope_synthetic_addenda") { distributed = true }
    allow(provider).to receive(:get).with("envelope_synthetic_addenda") do
      data = provider_signature_record(revision.reload, status: distributed ? "PENDING" : "DRAFT")
      data.fetch("recipients").each { |person| person["sendStatus"] = "NOT_SENT" } unless distributed
      data
    end

    SignatureDeliveryJob.perform_now(operation.id)
    expect(provider).to have_received(:create).once
    expect(provider).to have_received(:distribute).once
    expect(operation.reload.state).to eq("confirmed")
    expect(revision.reload).to have_attributes(status: "awaiting_signatures", approval_digest: revision.content_digest)
  end

  it "explains why a complete standalone agreement cannot be prepared for signing" do
    standalone = Agreement.create!(company:, created_by: admin, client:, kind: "client", title: "Synthetic standalone agreement",
      document: { type: "doc", content: [{ type: "paragraph", content: [{ type: "text", text: "Complete agreement clause." }] }] })
    allow(Agreements::SignablePdf).to receive(:new).and_call_original

    expect { prepare(agreement_id: standalone.id, lock_version: standalone.lock_version) }
      .not_to change { [SignatureRequest.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch("errors")).to eq("Only agreements created from a template can be prepared for signing here.")
  end

  it "keeps the required-fields guidance for incomplete template-derived content" do
    agreement.update!(fields: [{ "key" => "legal_name", "label" => "Legal name", "type" => "text",
                                "role" => "admin", "required" => true, "read_only" => false, "options" => [] }])
    allow(Agreements::SignablePdf).to receive(:new).and_call_original

    expect { prepare(lock_version: agreement.lock_version) }.not_to change { [SignatureRequest.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.fetch("errors")).to include("Complete the required agreement fields and save")
  end

  it "creates no draft or blob if the agreement changes during rendering" do
    initial = snapshot
    allow(Agreements::SignablePdf).to receive(:new) do
      agreement.update!(title: "Edited during PDF rendering")
      instance_double(Agreements::SignablePdf, process: initial)
    end

    expect { prepare }.not_to change { [SignatureRequest.count, ActiveStorage::Blob.count] }
    expect(response).to have_http_status(:conflict)
  end
end
