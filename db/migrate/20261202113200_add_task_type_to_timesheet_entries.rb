# frozen_string_literal: true

class AddTaskTypeToTimesheetEntries < ActiveRecord::Migration[8.1]
  def change
    add_column :timesheet_entries, :task_type, :string, default: "development", null: false
  end
end
