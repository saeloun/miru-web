# frozen_string_literal: true

require "digest"

module Agreements
  class SignablePdf
    class Unavailable < StandardError; end
    class UnsupportedSource < ArgumentError; end

    Result = Data.define(:company_id, :agreement_id, :lock_version, :bytes, :sha256)

    def initialize(agreement:, expected_lock_version:)
      @agreement, @expected_lock_version = agreement, expected_lock_version
    end

    def process
      source = saved_source!
      html = DocumentHtml.new(source.document, fields: source.fields, values: source.field_values, signable: true).process
      bytes = PdfGeneration::HtmlTemplateService.new("agreements/signable", layout: false,
        locals: { title: source.title, body_html: html }).process
      unless bytes.is_a?(String) && bytes.start_with?("%PDF-") && bytes.rstrip.end_with?("%%EOF")
        raise Unavailable, "Agreement PDF rendering failed"
      end

      Result.new(company_id: source.company_id, agreement_id: source.id, lock_version: source.lock_version,
        bytes: bytes.freeze, sha256: Digest::SHA256.hexdigest(bytes).freeze)
    rescue Ferrum::Error => error
      raise Unavailable, "Agreement PDF rendering failed", error.backtrace, cause: nil
    end

    private

      def saved_source!
        unless @agreement.persisted? && !@agreement.has_changes_to_save? &&
            @expected_lock_version.is_a?(Integer) && @expected_lock_version >= 0 && @agreement.lock_version == @expected_lock_version
          raise ArgumentError, "Use the saved and reviewed agreement version"
        end

        source = Agreement.uncached do
          Agreement.find_by(id: @agreement.id, company_id: @agreement.company_id, lock_version: @expected_lock_version)
        end
        raise ActiveRecord::StaleObjectError.new(@agreement, "prepare") unless source

        unless source.agreement_template_id && source.source_template_version
          raise UnsupportedSource, "Use the saved and reviewed template-derived agreement version"
        end

        source
      end
  end
end
