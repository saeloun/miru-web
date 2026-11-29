# frozen_string_literal: true

json.id invoice.id
json.issue_date invoice.formatted_issue_date
json.due_date invoice.formatted_due_date
json.issue_date_iso invoice.issue_date&.iso8601
json.due_date_iso invoice.due_date&.iso8601
json.invoice_number invoice.invoice_number
json.reference invoice.reference
json.notes invoice.notes
json.amount invoice.amount
json.tax invoice.tax
json.invoice_taxes invoice.invoice_taxes do |invoice_tax|
  json.partial! "internal_api/v1/partial/invoice_tax", locals: { invoice_tax: }
end
json.amount_paid invoice.amount_paid
json.amount_due invoice.amount_due
json.base_currency_amount invoice.base_currency_amount
json.discount invoice.discount
json.status invoice.status
json.stripe_enabled invoice.stripe_enabled
json.currency(invoice.draft? && invoice.client&.currency.present? ? invoice.client.currency : invoice.currency)
