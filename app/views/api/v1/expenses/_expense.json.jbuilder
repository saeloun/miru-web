# frozen_string_literal: true

json.extract! expense,
  :id,
  :vendor_name,
  :category_name,
  :amount,
  :currency,
  :date,
  :type,
  :description,
  :notes,
  :receipts,
  :status,
  :paid_at,
  :submitter_name
