# frozen_string_literal: true

module Agreements
  class DocumentHtml
    TAGS = { "paragraph" => "p", "bulletList" => "ul", "orderedList" => "ol", "listItem" => "li",
      "table" => "table", "tableRow" => "tr", "tableCell" => "td", "tableHeader" => "th" }.freeze
    MARK_TAGS = { "bold" => "strong", "italic" => "em", "underline" => "u", "strike" => "s" }.freeze
    SIGNING_TYPES = %w[signature initials].freeze

    def initialize(document, fields:, values:, signable: false)
      @document, @fields, @values, @signable = document, fields, values, signable
    end

    def process
      source = Document.new(@document, fields: @fields, values: @values)
      errors = source.errors
      raise ArgumentError, errors.join(". ") if errors.any?

      @fields_by_key = @fields.index_by { |field| field["key"] }
      if @signable
        missing = source.missing_required_keys.reject { |key| SIGNING_TYPES.include?(@fields_by_key.fetch(key)["type"]) }
        raise ArgumentError, "Required agreement content is incomplete: #{missing.join(', ')}" if missing.any?
      end
      render_node(@document)
    end

    private

      def render_node(node)
        type = node["type"]
        attributes = node.fetch("attrs", {})
        case type
        when "text"
          formatted(node, escape(node["text"]))
        when "mergeField" then formatted(node, render_field(attributes["key"]))
        when "hardBreak" then "<br>"
        when "horizontalRule" then "<hr>"
        when "pageBreak" then '<div class="page-break"></div>'
        else
          children = node.fetch("content", []).map { |child| render_node(child) }.join
          return children if type == "doc"

          tag = type == "heading" ? "h#{attributes.fetch('level')}" : TAGS.fetch(type)
          "<#{tag}#{html_attributes(type, attributes)}>#{children}</#{tag}>"
        end
      end

      def formatted(node, content)
        node.fetch("marks", []).reduce(content) do |text, mark|
          tag = MARK_TAGS.fetch(mark["type"])
          "<#{tag}>#{text}</#{tag}>"
        end
      end

      def render_field(key)
        field = @fields_by_key.fetch(key)
        value = @values[key]
        return '<span class="signing-slot">&nbsp;</span>' if @signable && SIGNING_TYPES.include?(field["type"])
        if value.nil? || (value.is_a?(String) && value.blank?)
          return "" if @signable

          return escape("[#{field['label']} — incomplete]")
        end
        return value ? "☑" : "☐" if field["type"] == "checkbox"

        escape(value)
      end

      def html_attributes(type, attributes)
        result = ""
        result += " style=\"text-align:#{attributes['textAlign']}\"" if attributes["textAlign"]
        result += " start=\"#{attributes['start']}\"" if type == "orderedList" && attributes["start"]
        if %w[tableCell tableHeader].include?(type)
          result += " colspan=\"#{attributes.fetch('colspan', 1)}\" rowspan=\"#{attributes.fetch('rowspan', 1)}\""
          result += " style=\"width:#{attributes['colwidth'].sum}px\"" if attributes["colwidth"]
        end
        result
      end

      def escape(value)
        ERB::Util.html_escape(value.to_s)
      end
  end
end
