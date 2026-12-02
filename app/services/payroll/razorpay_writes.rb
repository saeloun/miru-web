# frozen_string_literal: true

module Payroll
  module RazorpayWrites
    SWITCH = "MIRU_PAYROLL_RAZORPAY_WRITE_ENVIRONMENT"
    ENVIRONMENTS = %w[test live].freeze

    def self.environment_for(key_id)
      key = key_id.to_s
      return "test" if key.start_with?("rzp_test_")
      return "live" if key.start_with?("rzp_live_")

      nil
    end

    def self.enabled?(company_id, environment)
      Entitlement.enabled?(company_id) && ENVIRONMENTS.include?(environment) && ENV[SWITCH] == environment
    end
  end
end
