# frozen_string_literal: true

class PreventDuplicateMercuryUsdRequests < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLE_NAME = "payroll_mercury_usd_payouts"
  INDEX_NAME = "index_mercury_usd_payouts_on_unique_request"
  COLUMNS = %i[company_id environment provider_request_id].freeze
  PREDICATE = "provider_request_id IS NOT NULL"

  def up
    index = existing_index
    return if index && index.fetch("valid")

    remove_index index.fetch("table_name"), name: INDEX_NAME, algorithm: :concurrently if index
    add_index TABLE_NAME, COLUMNS, unique: true, where: PREDICATE, name: INDEX_NAME, algorithm: :concurrently
  end

  def down
    index = existing_index
    remove_index index.fetch("table_name"), name: INDEX_NAME, algorithm: :concurrently if index
  end

  private

    def existing_index
      index = select_one(<<~SQL)
        SELECT i.indisvalid AS valid,
          pg_catalog.format('%I.%I', schema.nspname, target.relname) AS table_name,
          pg_catalog.pg_get_indexdef(i.indexrelid) = pg_catalog.format(
            'CREATE UNIQUE INDEX %I ON %I.%I USING btree (#{COLUMNS.join(", ")}) WHERE (#{PREDICATE})',
            candidate.relname, schema.nspname, target.relname
          ) AS exact_definition
        FROM pg_catalog.pg_index i
        JOIN pg_catalog.pg_class candidate ON candidate.oid = i.indexrelid
        JOIN pg_catalog.pg_class target ON target.oid = i.indrelid
        JOIN pg_catalog.pg_namespace schema ON schema.oid = target.relnamespace
        WHERE target.oid = pg_catalog.to_regclass(#{connection.quote(TABLE_NAME)})
          AND candidate.relname = #{connection.quote(INDEX_NAME)}
      SQL
      if index && !index.fetch("exact_definition")
        raise "#{INDEX_NAME} has a conflicting definition; inspect it before retrying this migration."
      end

      index
    end
end
