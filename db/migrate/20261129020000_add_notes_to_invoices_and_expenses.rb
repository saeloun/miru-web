# frozen_string_literal: true

class AddNotesToInvoicesAndExpenses < ActiveRecord::Migration[8.1]
  def change
    add_column :invoices, :notes, :text
    add_column :expenses, :notes, :text
  end
end
