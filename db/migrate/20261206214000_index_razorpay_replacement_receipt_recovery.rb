# frozen_string_literal: true

class IndexRazorpayReplacementReceiptRecovery < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "index_active_storage_blobs_on_razorpay_receipt_recovery"
  COLUMNS = %w[created_at id].freeze
  PREDICATE = "((key)::text ~~ 'payroll/razorpay-replacement-receipts/%'::text)"

  def up
    index = recovery_index
    return if index&.valid?

    with_lock_timeout do
      remove_index :active_storage_blobs, name: INDEX_NAME, algorithm: :concurrently if index
      add_index :active_storage_blobs, COLUMNS, where: PREDICATE, name: INDEX_NAME, algorithm: :concurrently
    end
  end

  def down
    return unless recovery_index

    with_lock_timeout do
      remove_index :active_storage_blobs, name: INDEX_NAME, algorithm: :concurrently
    end
  end

  private

    def recovery_index
      index = connection.indexes(:active_storage_blobs).find { |candidate| candidate.name == INDEX_NAME }
      return unless index
      return index if index.columns == COLUMNS && index.where == PREDICATE && index.using == :btree &&
        !index.unique && index.orders.empty? && index.opclasses.empty? && index.include.blank?

      raise ActiveRecord::MigrationError, "Unexpected definition for #{INDEX_NAME}"
    end

    def with_lock_timeout
      previous = connection.select_value("SHOW lock_timeout")
      safety_assured { execute "SET lock_timeout = '5s'" }
      yield
    ensure
      safety_assured { execute "SET lock_timeout = #{connection.quote(previous)}" } if previous
    end
end
