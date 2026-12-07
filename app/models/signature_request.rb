# frozen_string_literal: true

class SignatureRequest < ApplicationRecord
  class Conflict < StandardError; end

  EDITABLE_REVISION_STATUSES = %w[draft under_review changes_requested approved cancelled].freeze

  belongs_to :company
  belongs_to :created_by, class_name: "User"
  belongs_to :client, optional: true
  belongs_to :employment, optional: true
  belongs_to :current_revision, class_name: "SignatureRequestRevision", optional: true
  has_many :signature_revisions, class_name: "SignatureRequestRevision", dependent: :restrict_with_exception
  audited associated_with: :company, only: [:company_id, :created_by_id, :client_id, :employment_id, :current_revision_id]
  self.filter_attributes += [:title, :creation_key]

  validates :title, presence: true, length: { maximum: 200 }
  validates :creation_key, format: { with: Signatures::Configuration::ID }
  validates :creation_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :valid_links
  validate :fixed_identity, on: :update

  def agreement_backed?
    original_agreement_revision.present?
  end

  def verify_agreement_source!
    return if agreement_source_matches?(current_revision)

    raise Conflict, "This signing draft no longer matches the saved agreement source."
  end

  def agreement_source_matches?(revision)
    original = original_agreement_revision
    return true unless original
    return false unless revision

    primary, *supplements = revision.documents
    bound = original.documents.first
    bound.key?("agreement_source") && primary == bound && supplements.none? { |document| document.key?("agreement_source") }
  end

  def revise!(actor:, attributes:, upload: nil, supplements: false)
    previous = current_revision
    if previous && !EDITABLE_REVISION_STATUSES.include?(previous.status)
      raise Conflict, "This version is locked. Cancel the pending signature request before changing it."
    end
    documents, blobs = revision_sources(previous, upload, supplements:)
    revision = signature_revisions.new(created_by: actor, number: (previous&.number || 0) + 1,
      title: attributes.fetch(:title, title), documents:,
      recipients: attributes.fetch(:recipients, previous&.recipients || []),
      fields: revision_fields(previous, attributes, upload:, supplements:))
    revision.originals = blobs
    revision.save!
    update!(title: revision.title, current_revision: revision)
    revision
  end

  private

    def original_agreement_revision
      original = current_revision
      original = signature_revisions.find_by(number: 1) unless original&.number == 1
      original if original&.documents&.any? { |document| document.key?("agreement_source") }
    end

    def revision_sources(previous, upload, supplements:)
      return supporting_sources(previous, upload) if supplements
      return [previous.documents, previous.originals.blobs.to_a] unless upload
      if previous && agreement_backed?
        raise Conflict, "Prepare a new signing draft from the saved agreement to change its source."
      end

      upload.persist!
    end

    def revision_fields(previous, attributes, upload:, supplements:)
      if supplements
        primary_key = previous.documents.first.fetch("key")
        return previous.fields.select { |field| field.fetch("document_id") == primary_key }
      end

      upload ? [] : attributes.fetch(:fields, previous.fields)
    end

    def supporting_sources(previous, upload)
      original = original_agreement_revision
      raise Conflict, "Supporting PDFs require a signing draft from a saved agreement." unless original
      verify_agreement_source!
      raise Conflict, "This signing draft has no supporting PDFs to remove." if !upload && previous.documents.one?

      primary = original.documents.first
      validate_supporting_package!([primary, *upload&.documents])
      blob = original.originals.blobs.find(primary.fetch("blob_id"))
      documents, blobs = upload ? upload.persist! : [[], []]
      [[primary, *documents], [blob, *blobs]]
    end

    def validate_supporting_package!(documents)
      unless documents.size <= Signatures::Upload::MAX_FILES &&
          documents.sum { |document| document.fetch("byte_size") } <= Signatures::Upload::MAX_TOTAL_BYTES &&
          documents.sum { |document| document.fetch("pages").size } <= Signatures::PdfInfo::MAX_PAGES
        raise Signatures::PdfInfo::InvalidDocument, "The agreement and its supporting PDFs must fit within 10 PDFs, 25 MiB and 100 pages."
      end
    end

    def valid_links
      if (client && client.company_id != company_id) || (employment && employment.company_id != company_id) || (client && employment)
        errors.add(:base, "Choose at most one client or employment in this company")
      end
      if current_revision && current_revision.signature_request_id != id
        errors.add(:current_revision, "must belong to this request")
      end
    end

    def fixed_identity
      %w[company_id created_by_id client_id employment_id creation_key creation_digest].each do |attribute|
        errors.add(attribute, "cannot be changed") if will_save_change_to_attribute?(attribute)
      end
    end
end
