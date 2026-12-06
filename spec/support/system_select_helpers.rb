# frozen_string_literal: true

module SystemSelectHelpers
  def combobox_for(label)
    find("[role='combobox']", wait: 10) do |control|
      explicit_label = control["aria-label"]
      next explicit_label == label if explicit_label.present?

      control.evaluate_script("Array.from(this.labels || [], label => label.textContent.trim())").include?(label)
    end
  end

  def select_radix(label, value)
    combobox_for(label).click
    expect(page).to have_css("[role='listbox']", wait: 10)
    find("[role='option']", text: value, match: :first, wait: 10).click
    expect(combobox_for(label)).to have_text(value, wait: 10)
  end
end

RSpec.configure do |config|
  config.include SystemSelectHelpers, type: :system
end
