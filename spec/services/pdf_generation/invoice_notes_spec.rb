# frozen_string_literal: true

require "rails_helper"
require "open3"

RSpec.describe PdfGeneration::InvoiceService, "Notes" do
  let(:company) { create(:company, name: "Synthetic Notes Company") }
  let(:client) { create(:client, company:, name: "Synthetic Notes Client") }
  let(:invoice) { create(:invoice, company:, client:, invoice_number: "INV-NOTES-PDF") }

  it "renders escaped multiline Notes on distinct lines in the actual invoice PDF" do
    token = "BANKREFERENCE" * 20
    invoice.update!(notes: "Payment <review> & reference\nSecond instruction\n#{token}")
    create(:invoice_line_item, invoice:, timesheet_entry: nil, name: "Synthetic consulting", quantity: 60, rate: 100)
    allow(Ferrum::Browser).to receive(:new).and_call_original
    allow_any_instance_of(PdfGeneration::BaseService).to receive(:browser_options).and_return({ "disable-gpu" => nil })
    service = described_class.new(invoice.reload)

    Tempfile.create(["synthetic-invoice-notes", ".pdf"]) do |file|
      file.binmode
      file.write(service.process)
      file.flush
      text, status = Open3.capture2("pdftotext", file.path, "-", unsetenv_others: true)
      expect(status).to be_success
      expect(text).to include("Payment <review> & reference\nSecond instruction")
      expect(text.gsub(/\s+/, "")).to include(token)
      expect(service.html_content).to include("Payment &lt;review&gt; &amp; reference")
      expect(Capybara.string(service.html_content)).to have_no_css("review")

      bounds, bounds_status = Open3.capture2("pdftotext", "-bbox", file.path, "-", unsetenv_others: true)
      expect(bounds_status).to be_success
      words = Nokogiri::XML(bounds).xpath("//*[local-name()='word']")
      first_line = words.find { |word| word.text == "Payment" }
      second_line = words.find { |word| word.text == "Second" }
      expect(first_line).to be_present
      expect(second_line).to be_present
      expect(second_line["yMin"].to_f).to be > first_line["yMin"].to_f
    end
  end

  it "omits the Notes section when no text is present" do
    [nil, "", " "].each do |value|
      invoice.update!(notes: value)
      html = described_class.new(invoice.reload).html_content
      expect(Capybara.string(html)).to have_no_css(".notes-section")
    end
  end
end
