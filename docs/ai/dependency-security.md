# Dependency security maintenance

Updated 26 November 2026. Run all checks from the repository root:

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

## Approved audit exceptions

The user approved ignoring advisories without published fixes on 22 October 2026.
Only the exact CVEs below are ignored through each package.json's
`pnpm.auditConfig.ignoreCves`. Registry failures and other severities still fail CI.
These exceptions acknowledge remaining vulnerabilities; they do not repair them.

| CVE / advisory | Package and affected scope | Reason / removal condition |
| --- | --- | --- |
| [CVE-2026-93687 / GHSA-vfj7-8cjw-p6xm](https://github.com/advisories/GHSA-vfj7-8cjw-p6xm) | braces 3.0.3 in web, docs, and mobile build tooling | No patched release. Keep glob patterns trusted. Remove the exception when a patched compatible release or replacement is available. |
| [CVE-2026-85393 / GHSA-86w9-cpqp-85rv](https://github.com/advisories/GHSA-86w9-cpqp-85rv) | node-forge 1.4.0 through Expo CLI certificate tooling | No patched release. Do not accept untrusted signing material. Remove after a patched release and Expo export verification. |

Review these exceptions by 22 November 2026 and during every dependency update.
Unfiltered registry findings fell from 33 to 1 for web, 40 to 1 for docs, and 37
to 2 for mobile. The remaining four findings are the two CVEs listed above.
The sprintf-js advisory CVE-2026-97058 was withdrawn on 22 October 2026;
its temporary exception was removed after refreshing the registry audit.

The old bundler-audit exception for CVE-2026-38969 was removed: its CVE record
was withdrawn because further investigation found it was not a security issue.
There are no gem-audit or Brakeman suppressions added by this maintenance.
