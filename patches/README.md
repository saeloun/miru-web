# Dependency security backports

`pnpm audit` still reports the advisories below. CI preserves the unfiltered JSON
and accepts only these exact versions after checking every installed copy's
package metadata and runtime-file SHA-256 hashes and running exploit regressions.
All active minimatch, deepmerge and glob copies are checked even on a clean
report. Minimatch 11.0.10 and its pinned `@isaacs/nonrecursive-glob-match` 1.1.0
helper are attested separately from advisory exceptions. The helper proof covers
metadata and active CJS and ESM files. Stale 10.2.6 and earlier 11.x copies fail
even when the registry report is clean.
Unknown advisories, changed severity/version/files, muted findings, inconsistent
totals, missing installs, and audit/network errors fail CI. No CVE is ignored in
the package manifests. These are local remediation attestations, not upstream
fix releases or a claim of zero audit findings.

- [minimatch GHSA-cf2h-pxjq-68xw](https://github.com/advisories/GHSA-cf2h-pxjq-68xw):
  upstream 11.0.8 fixed quadratic wildcard compilation in `mergeRows`.
  The current 11.0.10 pin retains that fix and addresses the
  [shared matcher cache advisory](https://github.com/advisories/GHSA-3924-r96c-gp9w).
  glob 14.0.6 embeds affected code in its default minified bundles, so its shared
  metadata patch routes `main`, `module` and default CJS/ESM exports to the
  existing nonbundled entrypoints, which load the fixed external minimatch.
  The unused bundled files remain present; the patch does not rewrite them.
  The complete active glob CJS/ESM source closure and entry metadata are attested.
  Actual default exports are tested for bounded compilation and sync, async and
  stream walks with brace, hidden-file and ignore behavior. The verifier retains
  the legacy glob 7.2.3 fingerprint for historical evidence. No current workspace
  installs that version, and CI rejects its advisory.
- [minimatch GHSA-g3hv-75wg-m249](https://github.com/isaacs/minimatch/security/advisories/GHSA-g3hv-75wg-m249):
  minimatch 11.0.10 also carries the expansion and large-set deduplication bounds.
  Version 3.1.5 is included
  in the advisory database's broad version range but has neither the affected
  level-2 optimizer nor its preprocessing API; its exact source is attested and
  its callable export is tested. It is not replaced with incompatible v11.
- Expo CLI 54.0.28 uses tar 8 for archive fixes. Its template extraction patch
  hashes chunks as tar reads them. The mobile dependency check covers file
  selection, stripping, renaming, and the checksum.
- [deepmerge GHSA-gcqx-w48m-w2h4](https://github.com/advisories/GHSA-gcqx-w48m-w2h4):
  exclude `__proto__` keys unconditionally in the target and source copy loops of
  4.3.1's CJS and UMD bundles, following MIT upstream [PR 274](https://github.com/TehShrike/deepmerge/pull/274).
  This prevents returned-object prototype poisoning with null-prototype targets,
  null nested placeholders, and a malicious target. No upstream fixed release
  exists. Array merge, cloning, symbols and ordinary matching remain checked.
- deepmerge 2.2.1 (web Formik dependency): apply the same unconditional
  `__proto__` exclusion to its CJS, ES and UMD bundles. Formik requires `^2.1.1`,
  and neither `pnpm audit` nor Snyk reports this version, but unpatched 2.2.1 still
  returns an object with a poisoned prototype. Its exact source is attested and
  exploit-tested like the other backports.

Run hoisted mobile installs from `apps/mobile` itself. pnpm 9's `--dir` install
can write a nested patched package into the caller's node_modules on a repeated
install; the security tests reject that incomplete copy rather than ignoring it.

Review owner: Miru maintainers. Revisit on dependency upgrades and new advisories;
remove each attestation when a supported upstream release fixes it while
preserving the required caller API. Do not refresh hashes without reviewing the
source change and rerunning regressions and web/docs/mobile compatibility builds.
