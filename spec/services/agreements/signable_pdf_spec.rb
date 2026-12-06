# frozen_string_literal: true

require "rails_helper"
require "open3"

RSpec.describe Agreements::SignablePdf do
  let(:company) { create(:company) }
  let(:author) { create(:user) }
  let(:client) { create(:client, company:) }
  let(:title) { "Reviewed Services <North> & Co" }
  let(:fields) do
    agreement_fields + [field("fee", "Monthly fee", "number"), field("waiver", "Waiver", "checkbox"),
      field("reference", "Optional reference", "text", required: false),
      field("signature", "Client signature field", "signature"), field("initials", "Client initials field", "initials")]
  end
  let(:values) { { "legal_name" => "Synthetic <North> & Partners", "fee" => "62500.25", "waiver" => false } }
  let(:template) do
    AgreementTemplate.create!(company:, created_by: author, kind: "client", title: "Original template",
      document: agreement_document("Original template text"), fields:)
  end
  let(:agreement) do
    template.build_agreement(title:, client:, created_by: author, field_values: values).tap(&:save!)
  end

  it "renders the saved agreement version with guarded PDF bytes and no signing or database side effects" do
    agreement.update!(document: reviewed_document)
    template.update!(document: agreement_document("Later template replacement"))
    allow(Ferrum::Browser).to receive(:new).and_call_original
    allow_any_instance_of(PdfGeneration::BaseService).to receive(:browser_options).and_return({ "disable-gpu" => nil })

    result = nil
    expect { result = render(agreement) }.not_to change { persisted_state }
    expect(result).to have_attributes(company_id: company.id, agreement_id: agreement.id, lock_version: agreement.lock_version,
      sha256: Digest::SHA256.hexdigest(result.bytes))
    expect(result.bytes).to be_frozen
    expect(result.bytes).to start_with("%PDF-")

    draft_html = Agreements::DocumentHtml.new(agreement.document, fields:, values:).process
    draft = PdfGeneration::HtmlTemplateService.new("agreements/draft", layout: false,
      locals: { title:, body_html: draft_html }).process
    parsed_pdf(result.bytes) do |text, page_info, metadata|
      expect(page_info.fetch("sha256")).to eq(result.sha256)
      expect(page_info.fetch("pages").size).to eq(2)
      expect(metadata.lines.grep(/\ATitle:/).sole).to include(title)
      expect(text).to include(*reviewed_text)
      expect(text).not_to include("DRAFT", "incomplete", "Optional reference", "Client signature field",
        "Client initials field", "Original template text", "Later template replacement")
    end
    parsed_pdf(draft) do |text, _page_info, _metadata|
      expect(text).to include(*reviewed_text, "DRAFT", "For review only", "Optional reference", "Client signature field")
    end
  end

  it "rejects missing required content before constructing a renderer" do
    agreement.update!(field_values: values.merge("legal_name" => "   ").except("fee"))
    expect(PdfGeneration::HtmlTemplateService).not_to receive(:new)
    expect { render(agreement) }.to raise_error(ArgumentError, /incomplete: legal_name, fee\z/)
  end

  it "leaves signature and initials fields blank and will not accept authored signing values" do
    html = Agreements::DocumentHtml.new(reviewed_document, fields:, values:, signable: true).process
    expect(html.scan('<span class="signing-slot">&nbsp;</span>').size).to eq(2)
    expect(html).to include("☐", "&lt;b&gt;limitations&lt;/b&gt;")
    forged_values = values.merge("signature" => "Synthetic signature")
    expect do
      Agreements::DocumentHtml.new(reviewed_document, fields:, values: forged_values, signable: true).process
    end.to raise_error(ArgumentError, /Leave signing fields empty/)
  end

  it "rejects stale, dirty, unsaved and unrelated source rows before rendering" do
    stale = Agreement.find(agreement.id)
    agreement.update!(title: "New saved title")
    expect(PdfGeneration::HtmlTemplateService).not_to receive(:new)
    expect { render(stale) }.to raise_error(ActiveRecord::StaleObjectError)
    agreement.title = "Unsaved title"
    expect { render(agreement) }.to raise_error(ArgumentError, /saved and reviewed/)
    expect { render(agreement.dup) }.to raise_error(ArgumentError, /saved and reviewed/)
    standalone = Agreement.create!(company:, created_by: author, client:, kind: "client",
      title: "Standalone agreement", document: agreement_document, fields:, field_values: values)
    expect { render(standalone) }.to raise_error(ArgumentError, /template-derived/)
  end

  it "returns a safe error on renderer failures without including the source or PDF bytes" do
    renderer = instance_double(PdfGeneration::HtmlTemplateService, process: "%PDF-1.7\npartial data")
    allow(PdfGeneration::HtmlTemplateService).to receive(:new).and_return(renderer)
    expect { render(agreement) }.to raise_error(described_class::Unavailable, "Agreement PDF rendering failed")
    allow(renderer).to receive(:process).and_raise(Ferrum::Error, "Confidential renderer URL")
    expect { render(agreement) }.to raise_error(described_class::Unavailable, "Agreement PDF rendering failed") do |error|
      expect(error.cause).to be_nil
    end
  end

  def render(record)
    described_class.new(agreement: record, expected_lock_version: record.lock_version).process
  end

  def field(key, label, type, required: true)
    { "key" => key, "label" => label, "type" => type, "role" => "counterparty", "required" => required, "read_only" => false }
  end

  def reviewed_document
    agreement_document("Reviewed <b>limitations</b> & expenses").tap do |document|
      document["content"] += [field_line("Monthly fee: ", "fee"), field_line("Waiver: ", "waiver"),
        field_line("Reference: ", "reference"), { "type" => "pageBreak" },
        field_line("Client signing line: ", "signature"), field_line("Client initial line: ", "initials")]
    end
  end

  def field_line(text, key)
    { "type" => "paragraph", "content" => [{ "type" => "text", "text" => text },
      { "type" => "mergeField", "attrs" => { "key" => key } }] }
  end

  def reviewed_text
    [title, "Reviewed <b>limitations</b> & expenses", values.fetch("legal_name"), "Monthly fee: 62500.25",
      "Client signing line:", "Client initial line:"]
  end

  def persisted_state
    [agreement.reload.attributes, Audited::Audit.count, SignatureRequest.count, ActiveStorage::Blob.count, ActiveStorage::Attachment.count]
  end

  def parsed_pdf(bytes)
    Tempfile.create(["synthetic-agreement", ".pdf"]) do |file|
      file.binmode
      file.write(bytes)
      file.flush
      text, text_status = Open3.capture2("pdftotext", file.path, "-", unsetenv_others: true)
      metadata, metadata_status = Open3.capture2("pdfinfo", file.path, unsetenv_others: true)
      expect(text_status).to be_success
      expect(metadata_status).to be_success
      yield text, Signatures::PdfInfo.new(file.path).process, metadata
    end
  end
end
