---
id: weekly-timesheet-reminders
title: Weekly Timesheet Reminders
---

Miru can send a weekly reminder email to team members who logged fewer hours than their company's configured weekly working hours during the previous week.

## Evaluation Window (Company Timezone)

- Each company is evaluated using its configured **timezone** (`ActiveSupport::TimeZone[company.timezone]`, falling back to the application timezone when unset).
- The checked period is always the **previous calendar week** (`prev_week`: Monday through Sunday) in that company's timezone.

## Who Is Eligible

A user in a company receives a weekly reminder for the previous week only when **all** of the following conditions hold:

1. **Active user account**: the user record is kept (`company.users.kept`).
2. **Eligible role**: the user has the **`admin`** or **`employee`** role in that company. Other roles (such as `client` or `book_keeper`) are not sent weekly timesheet reminders.
3. **Opt-in notification preference**: the user has a `NotificationPreference` for that company with `notification_enabled: true` and `unsubscribed_from_all: false`.
4. **Kept employment during the target week**: the user has at least one kept (`employments.kept`) employment record in that company whose dates overlap the previous week `[start_date, end_date]`:
   - **Inclusive join boundary**: `joined_at <= end_date` (someone who joined on the last day of the target week is eligible; someone who joined after `end_date` is not).
   - **Inclusive resignation boundary**: `resigned_at >= start_date` (someone who resigned during the target week is still eligible for that week; someone who resigned before `start_date` is not).
   - **Unknown employment dates (compatibility)**: if `joined_at` is `NULL`, the join-date check passes; if `resigned_at` is `NULL`, the resignation-date check passes.
5. **Logged time below weekly threshold**: the user's combined kept timesheet entries and time-off entries for that company during `[start_date, end_date]` total less than `company.working_hours` (if `company.working_hours` is `0`, the threshold is `0` and no reminder is sent).

## Weekly Delivery Deduplication

Reminder delivery is deduplicated per `(user, company, week)` using a row lock on `NotificationPreference`:

- Before enqueueing the email, Miru locks the user's `NotificationPreference` row and checks `weekly_reminder_last_sent_for_week_start`.
- If `weekly_reminder_last_sent_for_week_start` already equals the target week's `start_date`, the reminder is skipped.
- Otherwise, Miru enqueues `SendWeeklyReminderToUserMailer#notify_user_about_missed_entries` via `deliver_later` and records `weekly_reminder_last_sent_for_week_start = start_date`.

This prevents duplicate reminders for the same week even if the scheduled job runs more than once.

## Scheduler Configuration vs. Actual Email Delivery

- **Scheduler configuration** defines *when* `WeeklyReminderToUserJob` is scheduled (for example, in `config/solid_queue.yml`).
- **Actual email delivery** also depends on active background workers processing the relevant queue, valid outbound mail provider configuration, and recipient inbox delivery.
- Having this feature documented or deployed in code **does not** by itself enable scheduled reminders or prove that an email was delivered in any given environment. Operators should verify the active worker schedule and mail delivery logs separately when confirming live reminder delivery.
