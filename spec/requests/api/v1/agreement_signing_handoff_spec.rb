# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Prepare a saved agreement for signing", type: :request do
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
