---
id: accounts-aging-report
title: Accounts Aging Report
---

The **Accounts Aging Report** summarizes unpaid invoice balances by client and groups overdue amounts into four aging buckets relative to the report date.

## What the Report Includes

The report queries active (non-discarded) clients in the current company that have at least one **billable project**, and aggregates invoices that meet all of the following criteria:

- **Kept invoices only (`Invoice.kept`)**: soft-deleted (discarded) invoices are excluded.
- **Outstanding balance**: `amount_due > 0`.
- **Eligible statuses**: `sent`, `viewed`, `paid` (for example, partially settled records that still carry an `amount_due > 0`), and `overdue`. Invoices in other statuses (such as `draft` or `declined`) are not included.

You can optionally filter the report to a subset of clients using `client_ids` and set a custom report date using `as_of_date` (defaults to the current date if omitted or invalid).

## Report Date and Aging Buckets

Each included invoice's `due_date` is compared against the report's `as_of_date` (`today`):

| Bucket | Due Date Window |
| --- | --- |
| **0–30 Days** | `today - 30 days <= due_date <= today` |
| **31–60 Days** | `today - 60 days <= due_date < today - 30 days` |
| **61–90 Days** | `today - 90 days <= due_date < today - 60 days` |
| **90+ Days** | `due_date < today - 90 days` |

- **Client total**: sums all included outstanding invoices for that client across the report (note that invoices with a `due_date` after `as_of_date` are still included in the client's `total` column while contributing `0` to the four overdue buckets).
- **Client ordering**: clients are sorted in descending order by total outstanding amount.
- **Report totals**: the summary row (`Total Amounts`) sums each aging bucket and the overall total across all included clients.
- **Exports**: the report can be downloaded as CSV or PDF using the same underlying aging calculation.

## Discarded Invoices Are Excluded

Discarded (soft-deleted) invoices do not contribute to client buckets or report totals.

### Synthetic Example (Before and After Discarding an Invoice)

Suppose **Northwind Synthetic LLC** has two `overdue` invoices as of `2026-06-30`:

- **INV-1001**: `$1,000.00` due `2026-06-15` (15 days overdue → **0–30 Days**)
- **INV-1002**: `$2,500.00` due `2026-05-10` (51 days overdue → **31–60 Days**)

| State | 0–30 Days | 31–60 Days | 61–90 Days | 90+ Days | Client Total |
| --- | ---: | ---: | ---: | ---: | ---: |
| **Before** discarding INV-1002 | `$1,000.00` | `$2,500.00` | `$0.00` | `$0.00` | `$3,500.00` |
| **After** discarding INV-1002 | `$1,000.00` | `$0.00` | `$0.00` | `$0.00` | `$1,000.00` |

## Currency Behavior and Limitations

- The report is displayed in the company's **`base_currency`**.
- When an invoice has a positive `base_currency_amount`, its remaining balance is prorated into the company's base currency as `ROUND(base_currency_amount * (amount_due / amount), 2)` (or `base_currency_amount` if `amount` is `0`).
- When `base_currency_amount` is absent or `0`, the report falls back to `ROUND(amount_due, 2)` directly without performing live exchange-rate conversion at report time.
- Multi-currency invoices without a stored `base_currency_amount` are therefore summed numerically alongside base-currency balances, and historical rates stored on the invoice are not revalued to current spot rates.
