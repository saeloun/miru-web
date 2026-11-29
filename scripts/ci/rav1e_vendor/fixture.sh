#!/bin/sh
# Protocol fixture only: no Rust compilation or software-remediation claim.
set -eu
recipe=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
apk --no-network --repositories-file /dev/null info --installed apk-tools=3.0.9-r0 abuild=3.17.0-r0 >/dev/null
sha256sum /usr/bin/abuild /usr/share/abuild/functions.sh /usr/bin/abuild-sign
grep -nE 'PATH=|abuild-sign|sigtype|dgstargs' /usr/bin/abuild /usr/share/abuild/functions.sh /usr/bin/abuild-sign
. "$recipe/signing_setup.sh"
MIRU_EXPECTED_SIGNER_SHA256=$(sha256sum "$recipe/abuild-sign" | cut -d ' ' -f 1)
export MIRU_EXPECTED_SIGNER_SHA256
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir -p "$work/packages" "$work/keys" "$work/wrong"
trust_digest() { ruby -rdigest -e 'puts Dir["/etc/apk/keys/*", "/lib/apk/keys/*"].sort.map { |p| [p, Digest::SHA256.file(p).hexdigest].join(":") }'; }
trust_digest > "$work/trust-before"
cp "$PACKAGER_PUBKEY" "$work/keys/miru-rav1e.rsa.pub"
# A different public key is only for the required wrong-key rejection.
openssl genrsa -out /run/miru-rav1e-keys/wrong.rsa 2048 >/dev/null 2>&1
openssl rsa -in /run/miru-rav1e-keys/wrong.rsa -pubout -out "$work/wrong/miru-rav1e.rsa.pub" >/dev/null 2>&1
chown -R builder:abuild "$work"
su -p builder -s /bin/sh -c '
  set -eu
  for target in /run/miru-rav1e-keys/bin/abuild-sign /run/miru-rav1e-keys/bin/abuild-apk-index \
    /run/miru-rav1e-keys/bin/grep /run/miru-rav1e-keys/bin/apk \
    /run/miru-rav1e-keys/index-keys/miru-rav1e.rsa.pub /run/miru-rav1e-keys/miru-rav1e.rsa.pub; do
    if (printf poison > "$target") 2>/dev/null; then exit 1; fi
  done
  test -r "$PACKAGER_PRIVKEY"
  test -w "$ABUILD_USERDIR"
'
printf 'Builder command poisoning rejected; signing access retained\n'
build_fixture() {
  version=$1
  dependency=$2
  target=$3
  mkdir -p "$work/$target"
  cat > "$work/$target/APKBUILD" <<EOF
pkgname=rav1e-libs
pkgver=${version%-r*}
pkgrel=${version##*-r}
pkgdesc="Disposable Miru APK protocol fixture, not rav1e software"
url="https://github.com/saeloun/miru-web"
arch="noarch"
license="MIT"
depends="$dependency"
package() { mkdir -p "\$pkgdir/usr/share"; printf fixture > "\$pkgdir/usr/share/miru-rav1e-fixture"; }
EOF
  chown -R builder:abuild "$work/$target"
  mkdir -p "$work/packages/$target"
  chown builder:abuild "$work/packages/$target"
  su -p builder -s /bin/sh -c "
    set -eu
    export PATH=\"\$MIRU_BUILDER_PATH\"
    signer=\$(command -v abuild-sign)
    printf 'Builder PATH=%s\\n' \"\$PATH\"
    printf 'Scoped signer=%s\\n' \"\$signer\"
    test \"\$signer\" = /run/miru-rav1e-keys/bin/abuild-sign
    test \"\$(sha256sum \"\$signer\" | cut -d ' ' -f 1)\" = \"\$MIRU_EXPECTED_SIGNER_SHA256\"
    cd '$work/$target'
    abuild -q -P '$work/packages/$target' rootpkg
    abuild -q -P '$work/packages/$target' index
  "
  built_package=$(ruby -e 'files = Dir[ARGV[0] + "/**/*.apk"]; abort "Expected one fixture APK" unless files.length == 1; puts files.first' "$work/packages/$target")
}
build_fixture 0.8.1-r0 '' vendor
vendor=$built_package
index=$(dirname "$vendor")/APKINDEX.tar.gz
tar -tzf "$index" | grep -Fx '.SIGN.RSA256.miru-rav1e.rsa.pub'
apk --no-network --repositories-file /dev/null --keys-dir "$work/keys" verify "$index"
if apk --no-network --repositories-file /dev/null --keys-dir "$work/wrong" verify "$index"; then exit 1; fi
apk --no-network --repositories-file /dev/null --keys-dir "$work/keys" --no-cache add "$vendor"
apk --no-network --repositories-file /dev/null info -v > "$work/original"
build_fixture 0.8.1_p20261129-r0 '' local
local_package=$built_package
cp "$local_package" "$work/valid.apk"
tar -tzf "$work/valid.apk" > "$work/members"
cat "$work/members"
grep -Fx '.SIGN.RSA256.miru-rav1e.rsa.pub' "$work/members"
digest=$(sha256sum "$work/valid.apk" | cut -d ' ' -f 1)
if sh "$recipe/offline_install.sh" "$work/valid.apk" "$work/wrong" "$digest"; then exit 1; fi
cp "$work/valid.apk" "$work/tampered.apk"
ruby -e 'p = ARGV.fetch(0); bytes = File.binread(p); abort "Short fixture" unless bytes.bytesize > 32; bytes.setbyte(20, bytes.getbyte(20) ^ 1); File.binwrite(p, bytes)' "$work/tampered.apk"
# Pass the changed checksum so rejection must come from APK, not our input hash.
tampered_digest=$(sha256sum "$work/tampered.apk" | cut -d ' ' -f 1)
if sh "$recipe/offline_install.sh" "$work/tampered.apk" "$work/keys" "$tampered_digest"; then exit 1; fi
build_fixture 0.8.1_p20261129-r0 'miru-fixture-missing=999' missing
missing=$built_package
missing_digest=$(sha256sum "$missing" | cut -d ' ' -f 1)
if sh "$recipe/offline_install.sh" "$missing" "$work/keys" "$missing_digest"; then exit 1; fi
apk --no-network --repositories-file /dev/null info -v > "$work/unchanged"
cmp "$work/original" "$work/unchanged"
sh "$recipe/offline_install.sh" "$work/valid.apk" "$work/keys" "$digest"
apk --no-network --repositories-file /dev/null info --who-owns /usr/share/miru-rav1e-fixture | grep -F 'rav1e-libs-0.8.1_p20261129-r0'
trust_digest > "$work/trust-after"
cmp "$work/trust-before" "$work/trust-after"
printf 'RSA256 / offline / wrong-key / tamper / missing-dependency / package-freeze fixture passed\n'
