# Salary and invoice integration QA — 28 November 2026

These four images contain synthetic local fixtures, including bank and phone
values. They were captured from tested source
`da25d8715bf4569161a3c2d47cc484efb1dda0d5`, tree
`ad927fd43399a3cc1a3f000c15b896dbb6aa7fb6`, after normally merging the invoice
source from develop into the salary 3.10.0 candidate.

| Capture | View |
| --- | --- |
| [Salary-history review](salary-history-review-375.png) | 375px administrator review |
| [Employee bank editor](employee-records-bank-edit-1400.png) | 1400px synthetic employee form |
| [Changed invoice entity](own-entity-binding-reset-1440.png) | 1440px bound-draft reset |
| [Remittance history](remittance-history-375.png) | 375px document correction history |

The tested source passed 297 examples across 20 focused backend files, including
salary readers/reviews, reports/exports, invoice privacy, concurrency and migration
rollback. The schema oracle accounted for all functions, triggers, constraints and
indexes, accepting only four previously reviewed PostgreSQL deparse pairs; both
salary metadata columns matched their expected nullable timestamp definitions.

One current anonymous headless Brave run passed 43 examples: 21 employee-record,
15 consultant-invoice and 7 remittance cases. Existing console/uncaught-error and
native download assertions remained active; all 11 invoice download receipts
matched expected SHA256. The mandatory plain and separate test-mode forced Vite
builds passed within their 30-second bounds. Before Brave started, test sourcemaps
matched all four current TSX components. All 594 compiled test files kept the same
before/after fingerprint:
`5e2ecdffc85d6b72a20fd962c340af91a34a10a8b103ba1f748027afca22277e`.

Visual inspection covered these four captures for readable text/forms/buttons and
overflow/clipping; it did not review all 42 captures or constitute a full design
panel. All 42 captures remain in the external QA packet. The invoice UI cases use
the existing synthetic PDF renderer fixture while checking private downloaded
bytes; this is not a new real-renderer qualification. No real transfer, customer
email, official receipt or tax filing occurred.

This evidence-only commit adds four PNGs copied byte-for-byte from the run and this
README. Runtime/test sources, dependencies and compiled assets remain identical
to tested `da25d8715`;
the 297/43 results are carried from that exact source, not rerun on the image commit.
Earlier screenshots remain historical evidence at their original immutable URLs.
