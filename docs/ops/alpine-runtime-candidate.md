# Alpine runtime candidate

`Dockerfile.alpine` is an isolated AMD64 production experiment. It does not select
an image for deployment or change the existing Debian Dockerfiles.

The official Ruby4.0.10 and Node24.22.1 Alpine3.24 images are pinned to their AMD64
manifest digests. Node/npm/pnpm exist only in the build stage. The candidate uses
Alpine packages for its runtime dependencies, including `openexr-libopenexr>=3.4.15-r0` and
`libxml2>=2.13.9-r5`, with no GNU ELF compatibility layer or private libxml2 patch.
The existing gem versions/platforms remain; the lockfile adds the musl platform.
The candidate excludes `development`, `test` and `ci` gem groups. Excluding only
the first two leaves shared CI tooling installed; the hosted inventory rejects
representative CI-only gems.
Ruby4 no longer includes `benchmark` by default; it is declared explicitly for
MiniMagick, and the runtime checks require the Rails framework engines to load.

The runtime verifier retains its Debian OpenEXR check and adds fail-closed APK
package/version checks with lower/equal/greater comparator controls. Its existing
EXR boundary, compiled PDF.js resources, logo thumbnails and Unicode/embedded-font
PDF checks are unchanged. The candidate also retains the pinned JSON gem and
literal `%s` duplicate-key check, Ruby/YJIT and extension checks, UID1000, the Bash
entrypoint and runtime-directory ownership. No Node or node_modules is copied to
the final stage. `HOME` is the writable application tmp directory.

Primary package definitions: [libxml2](https://raw.githubusercontent.com/alpinelinux/aports/3.24-stable/main/libxml2/APKBUILD),
[OpenEXR](https://raw.githubusercontent.com/alpinelinux/aports/3.24-stable/community/openexr/APKBUILD),
[vips](https://raw.githubusercontent.com/alpinelinux/aports/3.24-stable/community/vips/APKBUILD),
[Noto fonts](https://raw.githubusercontent.com/alpinelinux/aports/3.24-stable/community/font-noto/APKBUILD).
APK repositories remain maintained/rolling; record the exact installed closure
and image digest during qualification rather than treating these floors as a
reproducible package snapshot.

Local qualification covers source, lock preservation and lightweight checks.
The branch-only `alpine-runtime-evaluation.yml` workflow builds AMD64 on a standard
public Ubuntu runner and repeats the nonroot, offline verifier with a read-only
filesystem. It records installed APK/gem versions and bundled-library diagnostics,
without publishing images or retaining build caches. After package qualification,
the four explicit public package files and available sanitized scan/ELF JSON
evidence are retained for one day. No private keys or broad directories are
uploaded. Build or artifact-upload success does not qualify an image for production.
The next evaluation also scans the exact local image with checksum-pinned Trivy,
a fresh official vulnerability database, all severities and unfixed findings.
It preserves full findings without image environment/history. A separate readelf
inventory records native objects and rejects an unexpected GNU interpreter.

Record the actual hosted result before claiming APK/native/PDF/browser checks
passed. Exact ELF closure, unsuppressed vulnerability scans and application,
worker and entrypoint integration remain required before selecting any image.
Vendor versions alone do not prove ABI, parser safety or application compatibility.
On musl only, Nokogiri1.19.7 selects its Ruby source gem and builds against Alpine's
libxml2 and libxslt packages. Other platforms retain their existing selection.
The runtime must report matching system-library versions and the ELF inventory
must show libxml2/libxslt dependencies. This avoids relying on the precompiled
gem's separate bundled-library patch status. Actual compilation, linkage and
scan results must qualify this changed build before it can be selected.
Existing Debian/native, sanitizer, documentation and production holds remain.

The next source-only candidate adds one explicitly local APK rebuild of upstream
rav1e0.8.1, changing only locked rand0.9.1 to0.9.3. This is not an official Alpine
fix. The workflow prepares same-base tools and a disposable 2CPU/6GiB container;
private signing keys stay in an executable, scoped tmpfs and only the signed
APK/public key/provenance/qualification receipt enter the final offline install.
Fresh official-r0 guards, no-cache builds, package freezing, header/export/SONAME
surface checks, upstream tests, real AV1 encode/decode and positive Rust inventory
are mandatory alongside the existing unsuppressed scan and native checks.
The fake-package protocol passed separately; the real rebuild and complete image
evaluation have not run. These surface checks do not prove complete ABI/dlopen
behavior, and the local `_p` version requires removal when an official fix appears.
