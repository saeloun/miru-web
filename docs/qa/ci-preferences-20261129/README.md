# CI and email preferences repair

The original PR #2564 head `95646f9` completed document-tool installation, but its
479-example browser job failed two examples: an obsolete PTO-dialog scope and
resubscribing while the previous notification save was still pending.

On reconciled base `b05246a7`, the affected settings/PTO files were tested with the
three-file correction represented by alternate-index tree
`cc5a1508f9d3e00770a607a68b651ea687b8956d`. The old product failed the new held-save
assertion because Re-enable remained enabled. The repaired complete two-file
browser run passed 28 examples with zero failures or pending examples in anonymous
Brave. The test also checks the second held save and persisted monthly-digest
preference. Both fresh forced Vite builds and focused Ruby/JS lint passed.

The synthetic screenshot shows the first save held in flight and Re-enable
disabled. It was visually inspected; it does not show production, a live email,
payment or a complete responsive audit. SHA256:
`cdb81383ac1df6f079c8d40376010efa6b4e465aae952652be6be21399a34228`.

![Email preferences while the unsubscribe save is pending](preferences-save-pending.png)

The separate offline installer self-check covers cancellation handoffs,
descendant shutdown, uncertain append rollback and unrelated hosts records.
These local results do not replace the final pushed head's full hosted CI.
