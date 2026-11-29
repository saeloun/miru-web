# Multiline consultant invoice addresses

Synthetic local Brave captures for the address fix on public base `858e1343c49aae94a119d20968947e3b927ca947`, with release metadata for 3.10.4. All 17 PNGs were copied byte-for-byte from this public working-source run.

All **51 focused examples passed in this run**: 31 preparation, five real-PDF and 15 invoice UI examples. The browser cases assert server-stored multiline addresses at desktop/mobile widths and an empty browser console. UI PDF generation is stubbed; the separate five real-PDF examples exercise the renderer, parse actual PDF bytes, and check multiline address layout, literal HTML escaping and financial amounts. These screenshots show the UI, not PDF previews or production data.

Both normal and test Vite builds passed within their 30-second limits. All 3,600 frozen source hashes and the newly built test assets remained unchanged during the run. A fresh isolated PG15.19 database applied all 315 public migrations; no seeds, data migrations or schema-load ran. Database, renderer profiles and anonymous UI profile were removed. This is focused local evidence, not full-suite, hosted-CI or production qualification.

## Captures

| State | Desktop | Mobile |
| --- | --- | --- |
| Unconfirmed generation | [1440px: multiline address](generation-unconfirmed-1440.png) | [375px: bottom of form; address not visible](generation-unconfirmed-375.png) |
| Generated paid invoice | [1440px](generated-paid-1440.png) | [375px](generated-paid-375.png) |
| Linked original and paid statement | [1440px](linked-paid-statement-1440.png) | [375px](linked-paid-statement-375.png) |
| Approval waiting | [1440px](approval-waiting-1440.png) | [375px](approval-waiting-375.png) |
| Unreviewed admin | [1440px](admin-unreviewed-1440.png) | — |
| Own draft retained after refresh failure | [1440px](own-draft-retained-after-503-1440.png) | — |
| Sibling draft retained after refresh failure | [1440px](sibling-draft-retained-after-503-1440.png) | — |
| Changed entity binding reset | [1440px](own-entity-binding-reset-1440.png) | — |
| Save fields disabled while saving | [1440px](own-save-fields-disabled-1440.png) | — |
| Registered-GST generation unavailable | — | [375px](registered-generation-unavailable-375.png) |
| Registered-GST original linked | — | [375px](registered-linked-statement-375.png) |
| Reopened issued history | — | [375px](reopened-issued-history-375.png) |
| Uncertain evidence isolated by invoice | [1440px](uncertain-evidence-isolated-1440.png) | — |

The mobile unconfirmed-generation capture is scrolled to the form's bottom. It does not establish address visibility; the passing browser assertions verify the exact submitted address persisted.
