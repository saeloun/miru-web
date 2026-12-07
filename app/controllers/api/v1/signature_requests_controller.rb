# frozen_string_literal: true

require "tempfile"

class Api::V1::SignatureRequestsController < Api::V1::ApplicationController
  include AgreementAuthoring
  SUMMARY = %i[id company_id created_by_id client_id employment_id title current_revision_id lock_version created_at updated_at].freeze
  CREATE_KEYS = %w[company_id title creation_key client_id employment_id].freeze
  AGREEMENT_SOURCE_KEYS = %w[company_id agreement_id lock_version].freeze
  AGREEMENT_SOURCE_KEY_PREFIX = "agreement-source-"
  UPDATE_KEYS = %w[company_id lock_version title recipients fields].freeze
  SOURCES_KEYS = %w[company_id lock_version source_mode].freeze

  before_action do
    response.headers["X-Content-Type-Options"] = "nosniff"
  end
  rescue_from SignatureRequest::Conflict do |error|
    render json: { errors: error.message }, status: 409
  end
  rescue_from Signatures::PdfInfo::InvalidDocument do |error|
    render json: { errors: error.message }, status: 422
  end
  rescue_from Signatures::PdfInfo::Unavailable, Signatures::Upload::Unavailable do |error|
    render json: { errors: error.message }, status: 503
  end
  rescue_from ActionController::ParameterMissing, ActionController::BadRequest, JSON::ParserError, JSON::NestingError do
    render json: { errors: "Invalid signing request parameters" }, status: 400
  end
  rescue_from ActiveRecord::RecordNotUnique do
    render json: { errors: "This upload was already recorded. Reload before retrying." }, status: 409
  end

  def index
    authorize SignatureRequest
    records, pagination = agreement_page(company_requests.joins(:current_revision).select(*SUMMARY.map { |column| "signature_requests.#{column}" },
      "signature_request_revisions.status AS revision_status", "signature_request_revisions.number AS revision_number"))
    render json: { signature_requests: records.map { |record| metadata(record) }, pagination: }
  end

  def show
    record = find_request
    render json: { signature_request: details(record, record.current_revision) }
  end

  def create
    authorize SignatureRequest
    attributes = payload(CREATE_KEYS)
    return unless current_agreement_workspace?(attributes)
    if attributes[:creation_key].to_s.start_with?(AGREEMENT_SOURCE_KEY_PREFIX)
      raise ActionController::BadRequest
    end

    client = current_company.clients.kept.find(attributes[:client_id]) if attributes[:client_id].present?
    employment = current_company.employments.kept.find(attributes[:employment_id]) if attributes[:employment_id].present?
    upload = Signatures::Upload.new(params[:files])
    fingerprint = Digest::SHA256.hexdigest(JSON.generate([attributes[:title], client&.id, employment&.id, upload.creation_facts]))
    created = false
    record = nil
    upload.with_cleanup do
      current_user.with_lock do
        authorize_current_workspace!
        record, created = create_or_recover(attributes, client:, employment:, upload:, fingerprint:)
      end
    end
    render json: { signature_request: details(record, record.current_revision) }, status: created ? 201 : 200
  end

  def from_agreement
    authorize SignatureRequest, :create?
    attributes = payload(AGREEMENT_SOURCE_KEYS)
    return unless current_agreement_workspace?(attributes)

    validate_agreement_source!(attributes)
    agreement = Agreement.where(company: current_company).find(attributes[:agreement_id])
    authorize agreement, :show?
    version = attributes[:lock_version]
    fingerprint = Digest::SHA256.hexdigest(JSON.generate([current_company.id, current_user.id, agreement.id, version]))
    attributes[:creation_key] = "#{AGREEMENT_SOURCE_KEY_PREFIX}#{fingerprint.first(40)}"
    existing = current_user.with_lock do
      authorize_current_workspace!
      existing_agreement_creation(attributes, fingerprint)
    end
    return render json: { signature_request: details(existing, existing.current_revision) }, status: 200 if existing

    raise ActiveRecord::StaleObjectError.new(agreement, "prepare") unless agreement.lock_version == version

    source = render_agreement_source(agreement, version)
    record, created = persist_agreement_source(agreement, attributes, fingerprint, source)
    render json: { signature_request: details(record, record.current_revision) }, status: created ? 201 : 200
  end

  def update
    mutate
  end

  def sources
    mutate(replace: true)
  end

  def revision
    record = find_request
    render json: { signature_request: details(record, record.signature_revisions.find(params[:revision_id]), include_signatory: false) }
  end

  def original
    record = find_request
    revision = record.signature_revisions.find(params[:revision_id])
    data, document = revision.original_bytes(params[:key])
    record.audits.create!(action: "download", user: current_user, associated: current_company,
      audited_changes: { revision_id: revision.id })
    response.headers["Content-Security-Policy"] = "sandbox; default-src 'none'"
    send_data data, filename: document.fetch("filename"), type: "application/pdf", disposition: "attachment"
  rescue ActiveStorage::FileNotFoundError
    render json: { errors: "Document is unavailable. Contact your workspace administrator." }, status: 404
  end

  private

    def company_requests
      SignatureRequest.where(company: current_company)
    end

    def find_request
      company_requests.find(params[:id]).tap { |record| authorize record }
    end

    def authorize_current_workspace!
      authorize SignatureRequest, :create?
      raise Pundit::NotAuthorizedError unless current_user.current_workspace_id == current_company.id
    end

    def validate_agreement_source!(attributes)
      id = attributes[:agreement_id]
      version = attributes[:lock_version]
      unless id.is_a?(Integer) && id.positive? && version.is_a?(Integer) && version >= 0
        raise ActionController::BadRequest
      end
    end

    def render_agreement_source(agreement, version)
      Agreements::SignablePdf.new(agreement:, expected_lock_version: version).process
    rescue Agreements::SignablePdf::Unavailable
      raise Signatures::Upload::Unavailable, "The agreement PDF could not be prepared. Retry from the saved agreement."
    rescue Agreements::SignablePdf::UnsupportedSource
      raise Signatures::PdfInfo::InvalidDocument, "Only agreements created from a template can be prepared for signing here."
    rescue ArgumentError
      raise Signatures::PdfInfo::InvalidDocument, "Complete the required agreement fields and save the reviewed version before preparing it for signing."
    end

    def persist_agreement_source(agreement, attributes, fingerprint, source)
      Tempfile.create(["miru-agreement-", ".pdf"], binmode: true) do |file|
        file.write(source.bytes)
        file.flush
        attachment = ActionDispatch::Http::UploadedFile.new(tempfile: file,
          filename: "agreement-#{agreement.id}.pdf", type: "application/pdf")
        upload = Signatures::Upload.new([attachment])
        document = upload.documents.first
        unless document.fetch("sha256") == source.sha256
          raise Signatures::Upload::Unavailable, "The generated agreement could not be verified."
        end
        document["agreement_source"] = { "id" => source.agreement_id, "lock_version" => source.lock_version }

        upload.with_cleanup do
          current_user.with_lock do
            authorize_current_workspace!
            agreement.with_lock do
              authorize agreement, :show?
              if (existing = existing_agreement_creation(attributes, fingerprint))
                [existing, false]
              else
                expected = [current_company.id, agreement.id, attributes[:lock_version]]
                unless [source.company_id, source.agreement_id, source.lock_version] == expected &&
                    agreement.lock_version == source.lock_version
                  raise ActiveRecord::StaleObjectError.new(agreement, "prepare")
                end

                record = create_draft(attributes.merge(title: agreement.title), client: agreement.client,
                  employment: agreement.employment, upload:, fingerprint:)
                [record, true]
              end
            end
          end
        end
      end
    end

    def existing_creation(attributes, fingerprint)
      record = company_requests.find_by(creation_key: attributes[:creation_key])
      if record && (record.created_by_id != current_user.id || record.creation_digest != fingerprint)
        raise SignatureRequest::Conflict, "This upload reference belongs to different content. Start a new upload."
      end
      record
    end

    def existing_agreement_creation(attributes, fingerprint)
      existing_creation(attributes, fingerprint).tap do |record|
        record&.with_lock { record.verify_agreement_source! }
      end
    end

    def create_or_recover(attributes, client:, employment:, upload:, fingerprint:)
      if (record = existing_creation(attributes, fingerprint))
        [record, false]
      else
        [create_draft(attributes, client:, employment:, upload:, fingerprint:), true]
      end
    end

    def create_draft(attributes, client:, employment:, upload:, fingerprint:)
      record = SignatureRequest.create!(company: current_company, created_by: current_user, client:, employment:,
        title: attributes[:title], creation_key: attributes[:creation_key], creation_digest: fingerprint)
      record.revise!(actor: current_user, attributes:, upload:)
      record
    end

    def mutate(replace: false)
      record = find_request
      attributes = payload(replace ? SOURCES_KEYS : UPDATE_KEYS)
      return unless current_agreement_workspace?(attributes)

      upload, supplements = replace ? source_update(attributes) : [nil, false]
      operation = lambda do
        current_user.with_lock do
          record.with_lock do
            authorize record, :update?
            version = attributes[:lock_version]
            unless version.is_a?(Integer) && version >= 0 && version == record.lock_version
              raise ActiveRecord::StaleObjectError.new(record, "update")
            end
            record.revise!(actor: current_user, attributes:, upload:, supplements:)
          end
        end
      end
      upload ? upload.with_cleanup(&operation) : operation.call
      render json: { signature_request: details(record, record.current_revision) }
    end

    def source_update(attributes)
      return [Signatures::Upload.new(params[:files]), false] unless attributes.key?(:source_mode)

      case attributes.delete(:source_mode)
      when "supplements"
        [Signatures::Upload.new(params[:files]), true]
      when "remove_supplements"
        raise ActionController::BadRequest if params.key?(:files)

        [nil, true]
      else
        raise ActionController::BadRequest
      end
    end

    def payload(allowed)
      value = params.require(:signature_request)
      value = JSON.parse(value, max_nesting: 20) if value.is_a?(String) && value.bytesize <= Signatures::Configuration::MAX_BYTES
      value = value.to_unsafe_h if value.is_a?(ActionController::Parameters)
      raise ActionController::BadRequest unless value.is_a?(Hash) && (value.keys - allowed).empty?

      value.symbolize_keys
    end

    def metadata(record)
      record.slice(*SUMMARY).merge(status: record.has_attribute?(:revision_status) ? record[:revision_status] : record.current_revision.status,
        revision_number: record.has_attribute?(:revision_number) ? record[:revision_number] : record.current_revision.number)
    end

    def details(record, revision, include_signatory: true)
      result = metadata(record).merge(agreement_backed: record.agreement_backed?,
        revision: revision.slice(:id, :number, :title, :status, :content_digest, :signing_options, :created_at, :approved_at).merge(
        documents: revision.documents.map { |document| document.except("blob_id") }, recipients: revision.recipients, fields: revision.fields,
        delivery: revision.delivery_summary),
        revisions: record.signature_revisions.order(number: :desc).pluck(:id, :number, :status, :created_at).map do |id, number, status, created_at|
          { id:, number:, status:, created_at: }
        end)
      if include_signatory && SignatureRequest::EDITABLE_REVISION_STATUSES.include?(revision.status)
        signatory = client_signatory(record)
        result[:client_signatory] = signatory if signatory
        consultant = consultant_signatory(record)
        result[:consultant_signatory] = consultant if consultant
      end
      result
    end

    def client_signatory(record)
      return unless record.client_id

      client = current_company.clients.kept.find_by(id: record.client_id)
      signer_details(client&.signatory_name, client&.signatory_email)
    end

    def consultant_signatory(record)
      return unless record.employment_id

      today = current_company.resolved_time_zone.today
      employment = current_company.employments.kept.where(id: record.employment_id).where.not(joined_at: nil)
        .where("LOWER(employments.employment_type) IN (?)", %w[consultant contractor])
        .where("employments.resigned_at IS NULL OR employments.resigned_at >= ?", today)
      user = User.kept.joins(:employments).merge(employment).first
      signer_details(user&.full_name, user&.email)
    end

    def signer_details(name, email)
      name = name.to_s.strip
      email = email.to_s.strip
      return if name.blank? || name.length > 200 || name.match?(/[\x00-\x1F\x7F]/)
      return unless email.length <= 254 && email.match?(URI::MailTo::EMAIL_REGEXP) && !email.match?(/[\x00-\x20\x7F]/)

      { name:, email: }
    end
end
