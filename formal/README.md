# Formal verification

Lean models of Miru invariants. Translation from Ruby and TypeScript into Lean is manual.
`lake build` checks the Lean statements only. It does not extract or run the app.

This model covers bill status on create, including the Save Entry payload.
It does not cover review status, duration, edits, a missing project, or other ways of creating an entry.

Time-entry create currently proves:

- `accepted_status_is_not_billed`
- `blank_status_follows_project`
- `save_entry_round_trip`

`.github/workflows/formal.yml` reruns that check when `formal/`, the workflow,
`app/models/timesheet_entry.rb`, the web, CLI, and agent create controllers, or
`app/javascript/src/components/TimeTracking/EntryForm.tsx` change.

## Local check

```bash
cd formal && lake build --wfail
```

Pinned toolchain: see `lean-toolchain`.