# Changelog

## [3.11.10] - 2026-11-30

### Fixed

- Fix a critical WebSocket vulnerability that could corrupt messages or interrupt service.

## [3.11.1] - 2026-11-29

### Fixed

- Use the resolved company timezone for API requests so dashboard financial metadata and hiring date filters handle GMT-prefixed workspace timezones consistently.

## [3.11.0] - 2026-11-29

### Fixed

- Keep invoice and expense Notes after saving, editing, clearing and reopening them, preserve their line breaks in invoice previews and PDFs, and filter submitted Notes from request logs.

## [3.10.4] - 2026-11-29

### Fixed

- Preserve multiline billing addresses when preparing consultant invoices and displaying them in invoice PDFs and paid settlement statements.

## [3.10.3] - 2026-11-28

### Added

- Add an isolated Alpine runtime evaluation with signed native packages, PDF and image checks, and retained vulnerability evidence; production runtime selection is unchanged.

### Fixed

- Protect build-signing adapters from build-user writes and reject unsafe exported native artifacts.

## [3.10.2] - 2026-11-28

### Fixed

- Recover CI document-tool installation after DNS failures, bound cancellation cleanup, and preserve unrelated host-file edits.
- Keep email preference changes from being lost during an outstanding save.

## [3.10.1] - 2026-11-28

### Added

- Offer the signing provider's corresponding source across public, authenticated and embedded pages, including error pages and configured base paths.

### Fixed

- Keep signing-provider build caches separate when the configured base path changes.

## [3.10.0] - 2026-11-28

### Added

- Review uncertain salary history as an administrator, retaining valid terms or marking abandoned raises without deleting their original amounts and dates.
- See a review warning and administrator recovery links when legacy salary history needs confirmation before salary and financial costs can be shown.

### Fixed

- Show effective salary consistently in employee profiles, exports and profitability reports, excluding replaced pending raises and preserving reviewed decisions through later edits.
- Preserve existing salary settings for review when adding the first report-history entry.
- Keep salary review controls readable on mobile, preserve profile drafts before review navigation and distinguish employment links in combined reports.

## [3.9.0] - 2026-11-28

### Added

- Prepare paid consultant invoices from reviewed settlement facts or preserve an existing original, with private history and tracked email delivery.
- Retain private bank-issued remittance documents, correction history and payment/invoice links, with missing-document follow-up separate from confirmed credit.

### Fixed

- Keep invoice preparation private until payroll approval, preserve exact PDF amounts and prevent conflicting issuer-number reservations.
- Show an approval wait as a neutral status while retaining alerts for permission errors.
- Keep leave review controls stable while payroll loads, retain the selected report date and wrap long consultant names on mobile.
- Use a neutral PDF title when a document has none, keeping rendered content out of PDF metadata.

## [3.8.1] - 2026-11-28

### Fixed

- Save both company address lines without losing typed text or other unsaved settings.

## [3.7.3] - 2026-11-26

### Fixed

- Remove request parameters and SQL text from Sentry spans and breadcrumbs, and strip breadcrumb URL queries in errors and traces while retaining timing and status data.
- Update Ruby and affected SSH, web-server and request-protection dependencies to their security patches.

## [3.7.2] - 2026-11-20

### Fixed

- Make payroll audit checks consistently verify the event sequence across database query plans.

## [3.7.1] - 2026-11-19

### Changed

- Clarify the approvals, fees and payable limits to check before a first live Mercury payment.

### Fixed

- Require reviews for the exact commit being pushed, while accepting a complete no-UI review for changes without a user interface.

## [3.7.0] - 2026-11-19

### Added

- Connect Miru to PostHog for activation and subscription funnels, product usage, web vitals, error tracking and structured logs.
- Review masked sessions and collect optional product feedback. Personal, payroll, hiring, document and shared-invoice pages are excluded from replay, and tracking URLs omit private tokens.

## [3.6.24] - 2026-11-16

### Fixed

- Reject conflicting Mercury credit entries before they change balances or prematurely settle reimbursements. Exact retries still recover interrupted settlement.

## [3.6.22] - 2026-11-16

### Fixed

- Stop birthday and work-anniversary reminders for events after an employee leaves, while retaining events on their final day.

## [3.6.20] - 2026-11-15

### Fixed

- Keep employee profiles accessible when a previous PAN or contract attachment is missing.

## [3.6.19] - 2026-11-15

### Security

- Update MessagePack and Puma to patched versions.

## [3.6.17] - 2026-11-12

### Fixed

- Render salary-slip and invoice emails with fallback branding when an optional company logo file is unavailable.

## [3.6.14] - 2026-11-11

### Fixed

- Require Debian's patched OpenEXR package in production images while retaining supported image thumbnails and PDF generation.

## [3.6.12] - 2026-11-11

### Changed

- Verify the existing image-upload decoder safeguard during CI and runtime-image builds while retaining supported logo thumbnails and invoice PDF checks.

## [3.6.10] - 2026-11-11

### Fixed

- Default employee report months to the company timezone and retain the selected month when report definitions change.

## [3.6.9] - 2026-11-11

### Fixed

- Update mobile certificate tooling to node-forge 1.4.3 for published security fixes.

## [3.6.8] - 2026-11-11

### Fixed

- Refresh signing-provider dependencies and preserve validation after Zod fallback handling.
- Pass required SMTP STARTTLS through the provider's production Compose configuration.
- Render signing share previews on private origins without disabling image SSRF protection.

## [3.6.7] - 2026-11-11

### Fixed

- Preserve employee bank drafts while documents are uploaded and select bank countries independently of account currency.
- Reject stale employee-record writes and version changes to payroll details.

## [3.6.5] - 2026-11-10

### Changed

- Verify saved personal profile details and populated family information in insurance reports through browser and export checks.

## [3.6.4] - 2026-11-10

### Fixed

- Keep document review drafts marked as unsaved while their comments or approval evidence change.
- Start parallel tests when cached timing data is incomplete.
- Keep hiring browser checks stable while finalized decision history refreshes.

## [3.6.3] - 2026-11-10

### Fixed

- Wait for completed assignment history before opening interview controls in the full hiring journey test.

## [3.6.2] - 2026-11-10

### Removed

- Remove the retired Render deployment trigger while preserving container image builds and registry publishing.

### Fixed

- Keep transactional request fixtures on Rails' pinned connection while preserving real-commit payment and revocation tests.

## [3.6.1] - 2026-11-10

### Fixed

- Register the India tax browser-test error collector on the active page after sign-in so the first example checks console errors reliably.
- Retry pending signed-document downloads with Capybara's supported assertion error while preserving download identity and file-content checks.

## [3.6.0] - 2026-11-10

### Added

- Request missing bank or billing details from a consultant's payroll review while other ready consultants continue.
- Send private completion requests with workspace-specific self-service links and visible delivery status, without approving details or initiating payment.

### Fixed

- Reject billing identity and invoice authorization links for a different workspace before loading private profile data.

## [3.5.1] - 2026-11-10

### Fixed

- Record explicit bank country and account currency before preparing a new consultant or spouse payment, and verify the beneficiary again after bank details change.
- Review declared bank country, currency, branch and SWIFT in India payroll reports while keeping full bank details in the confidential frozen accounts email.
- Keep existing accepted payments and legacy split withdrawals readable while requiring complete, valid bank instructions for new requests.

## [3.4.2] - 2026-11-10

### Fixed

- Keep documentation dependency checks compatible with minimatch 11.0.5, including expansion limits and audit integrity checks.
- Update OmniAuth to 2.2.0 and Hashie to 5.2.0 while preserving sign-in, second-factor and workspace SSO behavior.

## [3.4.1] - 2026-11-10

### Fixed

- **Keep payroll exception decisions explicit.** Only explicit acknowledgements satisfy payroll exception review before saving a revision.
- **Preserve reviewed reimbursement eligibility.** Claims changed after eligibility review require a fresh preview before payroll capture.
- **Keep historical leave retries consistent.** Overlapping retries return the original accepted decision without duplicating its recovery.

## [3.3.0] - 2026-11-09

### Added

- **Approve consultant leave before payroll.** Configure a reconciled opening, earned leave and borrowing limits, then record explicit paid, unpaid, advance, deferred, waived or correction decisions for missing hours.
- **Review leave at year end and exit.** Keep outstanding advances, deferred cases and cash recoveries visible, with private review notices and recorded decisions.
- **Read approved leave in India payroll reports.** Retain paid leave and opening, accrued, advance, deferred and closing balances in the approved report and accounts email.
- **Review fees for partial service months.** Record an explicit service-period base fee for joining, leaving or changed terms before leave decisions and payroll approval; fees are never automatically prorated.
- **Record consultant invoice permission.** Consultants can grant or withdraw authorization and read its history, including after exit. Saving permission does not issue an invoice.
- **Confirm changes to bank accounts.** Re-enter the account number when saving primary consultant bank details. Assigned payroll reviewers receive a generic change notice without bank values.
- **Review private billing and tax facts.** Consultants submit declared legal name, address, PAN/GST applicability and private evidence for a separate accounts review before new payments. This does not establish government verification or select tax rates.

### Changed

- **Prepare payroll from approved leave decisions.** Each consultant requires a policy approved by an active owner or admin before a new payroll revision. Changes to attendance, policy or decisions require fresh review; accepted bank reports retain their approved values.
- **Keep existing transfers intact.** Later payroll revisions retain the original approved source, amounts and claims for transfers already started. New transfers and remaining split legs still need current review and source checks. Changed facts can hold an unsent leg; reconcile bank status without bypassing the hold.
- **Back up before deployment.** Take a verified backup and follow the [deployment guide](docs/payroll-pto-ledger.md). After financial adoption, older application versions cannot safely write to the new ledger; the final migration prevents destructive rollback. Use a reviewed forward correction or restore a compatible database and application together.

### Fixed

- **Recover leave adjustments once.** Preserve reservations through partial or uncertain payments, settle against confirmed credit and reopen review after a return, including carried split payments.
- **Keep minute-based pay exact.** Calculate leave quantities and pay from exact minutes so display rounding cannot change a deduction, available balance or payment amount.
- **Preserve historical leave balances.** Prevent backdated decisions and policy changes from spending an already consumed balance or moving an earlier balance into a later month.
- **Reconcile replacement payments safely.** Require a fresh payroll revision when a carried leave reservation loses its original payment, and finish return review only after every affected recovery is resolved.
- **Limit assigned payroll review to eligible consultants.** Keep initial preparation available while rejecting unconfigured or out-of-period subjects before reading their leave facts.
- **Keep opening leave identities consistent.** Validate opening dates independently of the database session's date display format.
- **Keep billing navigation stable.** Profile sections loading in the background no longer move the billing-identity link during a click.

## [3.2.1] - 2026-11-09

### Fixed

- Birthday and work-anniversary reminders recheck corrected profile dates before sending, preventing stale messages and missing-date failures.
- Signing cancellations finish after provider confirmation without duplicate completion records. Document-list and download failures show the appropriate retry guidance.

### Added

- An isolated AMD64 build check and downloadable image archive for the self-hosted signing provider, without publishing or deploying it.

## 3.0.8 - 2026-11-08

### Fixed

- Payment-provider credentials and QuickBooks tokens can keep their encryption key when session signing keys change. Before rotation, securely pin `PROVIDER_CREDENTIALS_ENCRYPTION_SECRET` to the existing signing key as described in `.env.example`. This does not rotate or re-encrypt stored credentials.

## 3.0.7 - 2026-11-08

### Added

- Private hiring intake, forms and assignment review; separately confirmed candidate communications with retained attempts and delivery reconciliation; interviews and feedback, approved offers and hire invitations, pipeline reporting, and explicitly approved retention. Forms and retention start disabled; local verification does not establish external-provider or production readiness
- Consultant payroll can now be prepared, reviewed and approved in the app, with reimbursement claims reserved against the run and never prorated, spouse-split transfers, and Mercury approval requests with bank status tracking and INR credit reconciliation. Disabled by default; Mercury writes need a separate server switch and have not been exercised against a real Mercury account
- Razorpay account connection: workspace owners and admins can connect or create a Razorpay account on Razorpay's hosted flow and collect INR invoice payments into it. Off unless `RAZORPAY_OAUTH_ENABLED` and `RAZORPAY_OAUTH_COLLECTIONS_ENABLED` are set; it does not activate Payroll or payouts
- Editable organization profitability plans with saved baselines, monthly capacity/rate/compensation and overhead assumptions, cash/runway scenarios, original source warnings, and authorized expiring CSV exports
- Organization Compensation Burn and Profitability reports for active owners and admins with Pro access, including dated compensation and billing rates, INR/USD conversion, utilization and margin breakdowns, period comparisons, data-readiness counts, and audited expiring CSV downloads
- Private approved-provider salary-slip imports and publication, employee tax-evidence review, consultant payment previews, and a bounded India annual salary/interest tax comparison
- Encrypted employee records, private PAN/contracts, manually recorded payment history, customizable CSV reports, and opt-in birthday/work-anniversary reminders
- UPI payment settings with free Miru-branded QR generation for INR invoices, including public invoice and PDF invoice display
- Razorpay webhook handling for cancelled and expired Payment Links, plus `payout.updated` status refreshes
- Razorpay onboarding docs with exact Payment Links and RazorpayX webhook setup steps
- Miru CLI `invoice create` and matching MCP `miru.invoice.create` support for draft invoice creation from terminal or agent workflows
- Miru CLI installs and upgrades now resolve the latest tagged CLI release instead of the moving `main` branch
- Falcon server support and a parallel system-spec runner with schema-aware database prep skipping
- CRUD-focused system coverage for invoice editing and time-tracking flows

### Changed

- Employee reports batch monthly source queries and preserve exact decimal reimbursement totals; stale-workspace mutations retain their conflict response
- Invoice PDFs keep ordinary-sized line items together, avoid an unnecessary external stylesheet request, and omit document contents from failure logs
- Invoice creation and editing now guard against duplicate draft line items, preserve zero-value amounts, and clamp totals to zero when the last line item is removed
- Invoice line-item rows now prefer employee first/last names over description-backed fallback text so selected employee names render correctly on new invoices (rendering-only change, no DB impact)
- Invoice line-item rate lookups now resolve project-member hourly rates per project consistently, preventing missing rates when generating invoices across multiple projects or after member-removal workflows
- Time-tracking entry creation no longer shows a duplicate saved entry before refresh when the visible list rehydrates
- Draft invoice line-item inputs now stay visually aligned with the standard invoice row layout while typing a new manual entry
- Client creation forms now mark all required fields consistently and show a live "Missing required fields" summary when the submit button is disabled
- Time-tracking entry flows now rehydrate saved state reliably on the same page and use more stable system-spec selectors
- System-spec support code was consolidated by removing dead helper modules and stabilizing auth/request-capture teardown
- Weekly reminder processing now better distinguishes legacy hour-based timesheet data from minute-based entries to avoid false reminder emails for users who met weekly hour targets
- Mailer layout branding now uses asset helper URLs with production `action_mailer.asset_host` to keep email logo assets resolvable in production mail clients
- Razorpay Payment Settings now copies the production webhook URLs with the required event names for faster dashboard setup

### Fixed

- Manual India handoff refresh now updates the payroll revision, approval status and totals and resets the previous confirmation.
- Purchase analytics and plan purchase alerts are no longer lost when queueing fails or a process dies after a subscription becomes paid. Run the migration and restart the Solid Queue dispatcher to load the new recovery job.

## 3.0.6 - 2026-10-23

### Security

- Upgrade Rails to 8.1.4, Ruby to 4.0.9, Node to 24.22.1 LTS, and Go to 1.26.10; refresh gems and web, docs, and mobile packages.
- Include Ruby's regexp compilation fixes related to GitLab CVE-2026-89078, CVE-2026-93577, CVE-2026-97229, and CVE-2026-110264.
- Upgrade Brakeman and enforce Ruby and all three JavaScript dependency audits in CI.
- Document two narrowly scoped CVE exceptions without published fixes, with a review deadline of 22 November 2026; remove the withdrawn sprintf-js exception.

### Fixed

- Preserve mobile asset loading and CommonJS compatibility with patched image-size and brace-expansion dependencies.

## 3.0.5 - 2026-09-17

### Added

- PayPal invoice payments: connect a PayPal REST app in Payment Settings, accept payments on public and client invoices, and reconcile captures through verified webhooks

### Fixed

- PayPal capture now serializes concurrent checkout returns, rejects stale balances before charging, and safely records already-completed captures for reconciliation
- PayPal connection setup now preserves working credentials through transient API failures and requires a verified webhook before checkout
- Payment settings now enforce CSRF protection, validate PayPal ownership with an immutable reference, and keep payment QR codes readable in dark mode

## 3.0.4 - 2026-09-09

### Fixed

- Malformed multipart uploads no longer crash the request; the reports PDF throttle stops parsing request bodies and `EncodingSanitizer` answers 400 for every `Rack::Multipart` error
- Unverified form posts now fail with 422 instead of a `NoMethodError`, because `ApplicationController` explicitly enables exception-based CSRF protection
- Unknown `bill_status` or `review_status` values from the API return 422 instead of raising
- Database backups retry transient R2 errors with backoff and close their upload file handles

## 3.0.3 - 2026-09-07

### Fixed

- Harvest imports now keep long client and project names distinct when their 30-character prefixes collide

## 3.0.2 - 2026-09-07

### Fixed

- Time-tracking now shows permitted edit and delete actions for PTO and holiday entries, with server-enforced weekly cutoffs for employees

## 3.0.0 - 2026-03-29

Release owner: `Vipul A M`

### Added

- Render-first production deployment flow, with the `production` branch as the deploy branch for `app.miru.so`
- Render Blueprint support via [`render.yaml`](render.yaml) for one-click infrastructure setup
- Responsive mailer layout and local Rails mailer previews for core outbound emails
- Gravatar and uploaded-avatar fallbacks across the app shell and team surfaces

### Changed

- Dashboard defaults now emphasize year-to-date revenue trends
- Recently updated invoices now sort by `updated_at` descending instead of surfacing stale entries first
- Team listing loads the full production dataset instead of stopping at the first 10 rows
- Payments listing now supports infinite scrolling on larger datasets
- Release docs and repository metadata now reflect the Miru 3.0 release line and Render deployment path

### Removed

- Fly.io deployment configs, review-app scripts, and Fly-specific build hooks from the repository

### Verified

- Focused Rails and frontend test batches
- Vite production build
- Browser verification on the live app at `https://app.miru.so`
