# Use effective salary from the employee-records API

Use `employee_record.current_salary` to show the salary effective today in the company's timezone. Use the salary keys in `employee_record.private_details` to populate the administrator's salary settings editor. The configured settings can contain a future raise.

Active staff can call `GET /api/v1/employee_records` for their own record. An owner or administrator can pass `?user_id=42` for a visible staff member in the current workspace. `user_id` identifies the user. The salary history page uses `employee_record.employment.id` in its path. The employee-record response uses `Cache-Control: private, no-store` and contains private profile fields beyond the salary excerpts below.

## Read a scheduled salary

In this synthetic example, the company uses `America/New_York`. At `2026-11-16T04:30:00Z`, it is still November 15 there. The salary fields reflect that date.

```json
{
  "employee_record": {
    "private_details": {
      "salary_amount": "2000.00",
      "salary_currency": "INR",
      "salary_frequency": "monthly",
      "salary_effective_on": "2026-11-16"
    },
    "current_salary": {
      "salary_amount": "1000.00",
      "salary_currency": "INR",
      "salary_frequency": "monthly",
      "salary_effective_on": "2026-11-01"
    },
    "compensation_history_requires_review": false
  }
}
```

At `2026-11-16T05:00:00Z`, the same read returns `"2000.00"` and `"2026-11-16"` in `current_salary`. Amounts are decimal strings in the stated currency. If the first configured salary is still in the future, all four `current_salary` fields can be null even when the review flag is false.

## Handle salary history awaiting review

Unresolved legacy history returns HTTP 200 with the review flag set and current salary fields set to null.

```json
{
  "employee_record": {
    "current_salary": {
      "salary_amount": null,
      "salary_currency": null,
      "salary_frequency": null,
      "salary_effective_on": null
    },
    "compensation_history_requires_review": true
  }
}
```

Show **Salary history needs administrator review** when the flag is true. Leave the current amount unavailable. The configured settings are still present in `private_details` and may contain an abandoned raise. Version history belongs to the administrator's review page.

## Resolve a legacy raise and verify the result

1. As an owner or administrator, open the salary history from the employee-record warning or from an authorized compensation report warning. The form is at `/employee-records/:employment_id/salary-history`. Historical employments can be reviewed there. Save or cancel any edits on the profile before switching to the review form.
2. If the form offers **Add stored salary for review**, use it to preserve the unversioned salary as an unresolved observation. An undated observation keeps its declared effective date blank. Choose **Retain** or **Mark as abandoned** for every unresolved row based on the available records. Then click **Save salary history review** to apply the decisions before reading back the salary. The review preserves amounts, original dates, and row IDs. If the form reports that the history changed, reopen it and review the latest rows before submitting again.
3. For an active employment, read the employee record again. For example, consider three legacy monthly salaries of INR 1,000.00 from November 1, INR 2,000.00 from November 10, and INR 3,000.00 from November 20. On November 11 in the company timezone, retaining all three returns `"2000.00"` as `current_salary.salary_amount`. Marking the middle row as abandoned and retaining the other two returns `"1000.00"`. In both cases the review flag clears after all unresolved rows are resolved.

   The employee-record API excludes employments whose resignation date has passed. For a former employment, reopen the salary-history page and confirm the retained versions are marked **Reviewed** and no active salary history is awaiting review.
4. For a saved report with salary columns, download `/api/v1/employee_reports/:id/download?month=2026-11` as an owner or administrator. Unresolved salary fields show `Administrator review required`. After review the salary columns use the same current salary as the profile on the export date. The selected month scopes monthly report data such as working days and reimbursements.

## Verify the examples locally

Set `DATABASE_URL` to a prepared, disposable local PostgreSQL test database. These specs clear test rows. The request specs cover company-timezone transitions, role and workspace access, retain and abandon decisions, legacy observation and recovered CSV values. The report service spec checks the unresolved CSV marker.

```sh
rtk mise exec -- \
  env RAILS_ENV=test SKIP_VITE_TEST_BUILD=1 bundle exec rspec \
  spec/requests/api/v1/employee_records_spec.rb \
  spec/requests/salary_history_reviews_spec.rb \
  spec/requests/salary_history_legacy_observation_spec.rb \
  spec/requests/api/v1/employee_reports_spec.rb \
  spec/services/employee_reports/download_service_spec.rb
```
