# Formal verification

Lean models of Miru invariants. Translation from Ruby or TypeScript into Lean is manual;
`lake build` checks the Lean statements only.

## Local check

```bash
cd formal && lake build --wfail
```

Pinned toolchain: see `lean-toolchain`.