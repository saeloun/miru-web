# Dependency security maintenance

Updated 1 December 2026. Run all checks from the repository root:

```sh
rtk mise exec -- bundle exec bundler-audit check --update
rtk mise exec -- bundle exec ruby-audit check
rtk mise exec -- bundle exec brakeman -q -w2
rtk mise exec -- pnpm audit
rtk mise exec -- pnpm --dir docs audit
rtk mise exec -- pnpm --dir apps/mobile audit
```

CI runs these checks in the security-audit job. Brakeman was already present; it is
upgraded to 8.1.0. Keep its warnings visible and fix actionable findings.

The GitHub-hosted Linux CI document-tool installer bounds total HTTPS lookup time and APT execution.
If an Ubuntu archive lookup fails, it resolves only the three fixed archive hosts
through [Cloudflare's HTTPS resolver](https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/dns-json/),
whose hostname must still resolve. A failed HTTPS lookup omits only that host's
mapping and leaves APT to try its configured mirrors. Temporary mappings are
removed after installation, before the local PDF and image-tool checks.
The hosts lock coordinates only writers taking the same advisory lock; edits from
noncooperating writers are not protected. Removal retries one recoverable I/O failure
under a fresh lock, without retrying a changed owned block. Host-file edit failures
attempt to restore the prior bytes and fail the job; persistent I/O failures or an
uncatchable termination can prevent restoration. APT signature checks, all required tools
and the downstream test stages remain enforced. Its offline parser, deadline and
cleanup checks run with `python3 scripts/ci/install_document_tools.py --self-check`;
a complete Ubuntu CI run is required in addition to these checks.

Both CI jobs replace the step shell with `sudo` so cancellation reaches the installer.
TERM, INT, HUP and QUIT are deferred through resource cleanup; APT checks for pending
cancellation every 100 ms against its original deadline. A verifier already running
can take its existing 10-second timeout. After KILL, cleanup checks for live group
members and reports incomplete shutdown without replacing the original APT failure.

## Runtimes and package compatibility

The Debian trixie image explicitly installs `libopenexr-3-1-30`. Its final runtime
verifier requires version `3.2.12-1~deb13u1` or newer using `dpkg --compare-versions`,
with real Debian comparison controls for old, missing, fixed and newer versions.
[DSA-6618-1](https://lists.debian.org/debian-security-announce/2026/msg00538.html)
fixes CVE-2026-42216 and CVE-2026-42217 while retaining the existing trixie library
ABI. The explicit package changes the apt install layer; the minimum-version
check refuses a stale image even when its native loader tests pass. Existing EXR
positive/refusal, raster/logo and Unicode PDF checks remain required. A new exact
image must pass those checks and a fresh scan; this does not remediate libxml2's
separate CVE-2026-6653 or establish a clean scan for other installed packages.

- Rails 8.1.4.1 includes the [November 4 security fixes](https://rubyonrails.org/2026/11/4/Rails-8.0.5.2-and-8.1.4.1-have-been-released); Ruby 4.0.10 across mise, Gemfile, Docker, and CI.
- Node 24.22.1 LTS across local version files, mise, Docker build arguments, and CI.
  Legacy NodeSource Docker recipes select the Node 24 line and may receive newer patches.
- pnpm 9.15.9; mise uses the npm backend so pnpm runs on the configured Node runtime.
- Go 1.26.10 for the CLI, with the toolchain recorded in go.mod.

Ruby 4.0.10 includes the [November security fixes](https://www.ruby-lang.org/en/news/2026/11/18/multiple-vulnerabilities-in-regexp-and-string/)
for seven Regexp and String advisories affecting Ruby 4.0.0 through 4.0.9, as well
as the earlier [regexp compilation fixes](https://www.ruby-lang.org/en/news/2026/10/23/regexp-fixes-for-gitlab-cves/)
underlying GitLab CVE-2026-89078, CVE-2026-93577, CVE-2026-97229, and
CVE-2026-110264. These affect compilation of attacker-controlled patterns;
`Regexp.timeout` does not protect compilation.

The main Dockerfile pins the published official `ruby:4.0.10-slim` image by OCI
index digest. The other Docker recipes compile the official release archive on
Debian trixie, verify its SHA256, and copy the runtime into a separate image
without build tools. Their smoke checks verify the exact Ruby version, OpenSSL,
YAML, zlib, and YJIT availability. Kamal's build arguments match Ruby 4.0.10 and
Node 24.

The lockfile keeps net-ssh on the Kamal-compatible 7.x line with fixes for
[revoked keys](https://github.com/net-ssh/net-ssh/security/advisories/GHSA-hjwv-j52r-xcg7)
and [HTTPS proxy verification](https://github.com/net-ssh/net-ssh/security/advisories/GHSA-qcf4-j55x-72hv).
Puma includes the [MRI TLS fix](https://github.com/puma/puma/security/advisories/GHSA-4v6q-hvv7-49h9),
and rack-protection includes the 4.2.2 fixes for CookieTossing denial of service,
HostAuthorization suffix matching, and missing-Referer bypasses. These dependency
updates add no audit suppressions and do not establish deployed runtime behavior.

The existing brace-expansion CommonJS compatibility patches now target 5.0.12.
Mobile keeps React and React DOM at 19.1.0, matching Expo SDK 54 / React Native
0.81.5's embedded renderer. Expo's [compatibility guidance](https://expo.dev/changelog/mitigating-critical-security-vulnerability-in-react-server-components)
requires this pairing; the affected RSC packages are not installed in this app.
Mobile Metro 0.83.3 is patched to use image-size 2.0.3's named export and buffer
API, preserving path-based asset loading. Its compatibility check exercises a
real image buffer, a file path, and the empty-file rejection:

```sh
rtk mise exec -- pnpm --dir docs check:brace-expansion
rtk mise exec -- pnpm --dir apps/mobile check:dependencies
```

## Audit enforcement

Minimatch 11.0.10 retains the 11.0.8 fix for the high severity
[wildcard compilation advisory](https://github.com/advisories/GHSA-cf2h-pxjq-68xw)
and fixes the [shared matcher cache advisory](https://github.com/advisories/GHSA-3924-r96c-gp9w).
Web and mobile keep glob 14.0.6, with its default exports routed to the existing
nonbundled entrypoints so they use fixed external minimatch. Its unused bundled
files remain present. Docs pins minimatch 11.0.10 directly. The reviewed
typescript-estree and Expo callers also select 11.0.10. CI checks its pinned
`@isaacs/nonrecursive-glob-match` 1.1.0 helper metadata and active CJS and ESM
files. Stale 10.2.6 and earlier 11.x copies fail even on a clean audit. Legacy
minimatch 3.x retains its caller API. Default glob consumers and every active
glob source file are checked alongside minimatch and deepmerge.

CI runs `scripts/ci/dependency_audit.mjs` for web, docs and mobile and retains
unfiltered registry reports. It accepts only the exact installed-version/source
attestations described in `patches/README.md`, after
running the exploit and compatibility regressions. Unknown advisories, changed
severity or files, incomplete installs, inconsistent totals and registry errors
fail the audit. Package manifests do not ignore CVEs.

Run the regressions before the audit:

```sh
rtk mise exec -- node --test scripts/ci/dependency_security_test.mjs scripts/ci/dependency_audit_test.mjs
rtk mise exec -- node scripts/ci/dependency_audit.mjs
```

For an unreviewed installed version, run
`pnpm install --frozen-lockfile --ignore-scripts` from the affected workspace
(`.`, `docs` or `apps/mobile`), then repeat these checks from the repository
root. If this persists after a fresh frozen install, the lockfile resolves an
unreviewed version; maintainer review is required. An intentional version
upgrade requires source review under the backport policy; never refresh hashes
just to silence the failure.

Remove a local attestation
when a supported upstream release fixes the issue while preserving the caller
API; do not refresh file hashes without reviewing the source and regressions.
