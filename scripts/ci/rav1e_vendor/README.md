# Experimental local rav1e package

This is an unqualified local rebuild proposal, not an official Alpine update.
The upstream source remains rav1e 0.8.1. The lock update advances rand 0.9.1 to
0.9.3 and updates rav1e's matching dependency reference. The 271 other package
records and all transitive dependency versions remain unchanged, as do upstream
build/test flags. `inputs.json` binds the official archive, recipe and lock.

`Dockerfile.fixture` builds tools only; its CMD runs a small future protocol
test in a separate network-disabled, resource-bounded container, not a Rust build.
It checks RSA256 APKv2 signatures, one-key scoped trust, normal offline install,
wrong-key/tamper/missing-dependency rejection, unchanged unrelated packages and
unchanged global public keys. Private keys exist only in its explicit tmpfs.
The fake-package protocol passed in an isolated pinned AMD64 container after
retained failures exposed an APK metadata query error and Docker's default
noexec tmpfs. Its scoped mount requires explicit `exec`; the shared setup now
checks actual mount flags and directly executes the adapter before packaging.
Private keys existed only in that removed container's tmpfs. This protocol
fixture does not rebuild rav1e or compile Rust.

Dockerfile.alpine's `rav1e-tools` stage runs through the evaluation workflow.
It runs `bash /opt/rav1e/build.sh /out RUN_ID-RUN_ATTEMPT` in a disposable
2CPU/6GiB/256PID container with a 1500-second deadline.
Its executable key tmpfs is at `/run/miru-rav1e-keys`;
no private key is copied to `/out`. Only the signed libs APK, public key,
provenance and qualification receipt enter a named read-only build context.
The final installer checks those receipts, matching runtime package closure,
normal signature/dependency resolution, package freeze and qualified .so bytes.
The workflow retains only those four public files and available sanitized
scan/ELF JSON evidence for one day, including when a later scan fails. An evidence
artifact is not a statement that the image passed its remaining gates.
At revision `695e50f`, the real Rust build, upstream workspace tests, five APKs
and signed repository index completed. Evaluation then stopped while resolving
the vendor header package. The direct-download correction at `85d6f72` passed
a bounded control with the exact pinned package and its official signature.
Neither result qualifies a complete image; check the current revision's
workflow artifacts for its full real-package and image evaluation.

Every evaluation must use `docker build --no-cache` and a new numeric run nonce;
`fresh_vendor.sh` refreshes official indexes and rejects any offer except r0.
A cached Docker RUN is not a fresh vendor check. The `_p` version sorts above a
future official r1, so this check is mandatory and the local route must be
removed when an official fix appears. Package managers/scanners may interpret
the local version incorrectly; retain both upstream and local identities in
provenance, without claiming an official fixed version or suppressing findings.

The prepared gates qualify against the exact vendor r0 package: compare SONAME
`librav1e.so.0.8`, exported symbol names/types and C header bytes; require the
unchanged upstream workspace tests and actual libavcodec AV1 encode/decode. These
surface checks do not prove complete ABI or dlopen behavior. Then run
all native/PDF/EXR and ELF controls and the full unsuppressed Trivy scan.
`check_scan.py` additionally requires positive embedded rand 0.9.3 inventory;
absence of the old finding alone is insufficient. The header/export/SONAME,
AV1, image, native/PDF/EXR, ELF and full-scan gates were not reached in the
`695e50f` evaluation. Final-rootfs scanning also does not prove old lower image
layers contain no vulnerable bytes. This recipe alone approves no release or
deployment.

Offline source checks: `python3 -m unittest discover -s scripts/ci/rav1e_vendor
-p 'test_*.py' -v` (requires Ruby on PATH). These use fake metadata and a stub
signer; they are not APK-format or cryptographic integration proof.
