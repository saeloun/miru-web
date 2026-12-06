# frozen_string_literal: true

class PreventDuplicateMercuryUsdRequests < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :payroll_mercury_usd_payouts, [:company_id, :environment, :provider_request_id],
      unique: true, where: "provider_request_id IS NOT NULL", name: "index_mercury_usd_payouts_on_unique_request", algorithm: :concurrently
  end
end
