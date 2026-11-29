# Invoice and expense Notes verification

These synthetic captures cover the local fixes for #2551 and #2552. They show
saved invoice Notes in the full-page preview and saved expense Notes in the
reopened edit dialog. The invoice preview preserves both lines and displays
literal `<review>` text safely.

![Saved invoice Notes with two lines](invoice-notes.png)
![Saved expense Notes after reopening](expense-notes.png)
![Actual shared invoice PDF with Notes](invoice-notes-pdf.png)

The captures came from two actual anonymous headless Brave examples on the
Notes worktree based on `af1f56322537c131766de4d6eee8cf771a2f0700`.
The external `layoutfinal` receipt records 2 examples, 0 failures, 0 pending
and no browser console errors. Four compiled source maps matched their current
TypeScript inputs; all 594 test assets were identical before and after the run.
Both examples verify create, edit, clear and reload/reopen against stored Notes.
The invoice example also checks computed whitespace and actual line geometry.

The required 30-second forced Vite production build passed on these UI inputs.
A separate forced test-mode build preceded the final browser run. These browser
and build receipts predate the PDF and log-filter additions; their four
TypeScript inputs and dependencies remain identical. The 49-example API
selection predates the later update contract examples and PDF/privacy follow-up;
it is historical focused evidence, not a fresh whole-candidate backend result.

Two later focused API update examples check omitted Notes preserve their value
and explicitly empty Notes clear it. Their full two-file run passed 14 examples
in `contracts2`. The first run's invoice fixture exceeded the existing reference
length limit; that failure and the corrected-literal rerun are retained separately.

The later shared-PDF and request-log checks ran 8 examples: controlled RED had
two failures (the actual PDF omitted Notes and nested Notes were unfiltered),
then the corrected template and filter passed all 8. One actual anonymous Brave
render produced a one-page A4 PDF. Text extraction checks multiline literal
`<review>` text, long-token content and distinct line positions; blank Notes do
not create an empty section. The privacy example checks filtered nested invoice
and expense canaries while original submitted values remain usable.

The PDF PNG was rendered from the exact returned binary PDF using Poppler.
The PDF SHA-256 is `5f8d14e762ea032dea13d505df3ddd8611d6c91e909e61d1cf829d8376deaef8`.
The page was visually inspected: Notes line breaks and long-token wrapping are
visible, no Notes clipping was observed, and the synthetic total remains $100.

An earlier layout run passed both examples but failed the asset-stability
guard because the external runner omitted its explicit test build. That attempt
remains unqualified. The final run corrected the runner phase selection and
passed the unchanged guard; no app assertion or timeout was relaxed.

Evidence is retained externally under
`miru-notes-persistence-2551-2552-20261129/layoutfinal`. All database, storage,
browser profile and process resources belonged to this local run and were
removed. No production data or user browser profile was used. This is local
source verification; it does not establish deployment or production behavior.

SHA-256:

- `invoice-notes.png`: `db072c2628565cdd6cc5ca55b657a3b9e6463758ae54b60a92c82a83fe22302b`
- `expense-notes.png`: `6feede03862c10bd8313b0a35a7720465aee7807e7cf3dbe649b8f8aa6def57c`
- `invoice-notes-pdf.png`: `3aac4ec65e350f977b38d7d9f27b877507e097c4743d8b671a1bd292aa9e8218`

## Pending expense save

These two synthetic 1440px captures show the actual held create/update responses:
the native fieldset, Save and Cancel are disabled, and dismissal is blocked.
They were copied without editing from the passing `green2` browser run based on
source parent `433503c44cd03bf579a2c1545ec15dc42eaf615e`.

![Expense creation awaiting its response](expense-notes-pending-create.png)
![Expense update awaiting its response](expense-notes-pending-update.png)

The final eight Notes cases passed, including real POST/PATCH persistence,
reload/reopen and Escape/outside/close guards, with no console errors. Both
forced 30-second builds passed. A separate 375px run repeated only the two
held expense cases using identical compiled assets: both passed, with no
horizontal document, dialog or fieldset overflow. These are local checks,
not production or whole-application layout acceptance.

Tested source SHA-256:

- `ExpensesTable.tsx`: `e88abcaea8a78f921416345e69874561cbfca971f6834b560c621961da37065f`
- `expenses/crud_spec.rb`: `c78564d4d778ecb9db06c9e51ce7383426d14f03075591e12dec7133e9fb95c8`
- `expense-notes-pending-create.png`: `5c2a6f9c4a8edba9bacd1777ef8fab91360cc5b72e952e21d5e1e957908fd53d`
- `expense-notes-pending-update.png`: `4608625fc296308d508a10bf8b5185479c1371d237f0fd2162583a07bca0135e`

The external `miru-expense-notes-pending-save-2569-20261129` packet preserves
the original two RED failures, first GREEN, final fieldset GREEN and mobile
receipts separately. Owned database, storage and browser resources were removed.
