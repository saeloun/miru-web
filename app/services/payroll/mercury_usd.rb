# frozen_string_literal: true

module Payroll
  # US domestic bank facts for a consultant paid by ACH. International-wire fields stay optional.
  module MercuryUsd
    FIELDS = %w[bank_account_name bank_account_number bank_routing_number bank_account_type bank_account_currency bank_country].freeze

    # True when the stored profile can be matched to a Mercury ACH recipient.
    def self.bank_complete?(details)
      details.is_a?(Hash) && FIELDS.all? { |field| details[field].is_a?(String) && details[field].strip.present? } &&
        details["bank_account_number"].match?(/\A\d{1,17}\z/) && details["bank_routing_number"].match?(/\A\d{9}\z/) &&
        %w[checking savings].include?(details["bank_account_type"]) && details["bank_account_currency"] == "USD" &&
        details["bank_country"] == "US"
    end

    # Digest of the ACH identity, ignoring India wire fields on the same profile.
    def self.bank_digest(details)
      MercurySetup.digest(details.slice(*FIELDS).sort.to_h)
    end
  end
end
