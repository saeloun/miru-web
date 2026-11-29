#!/bin/bash
set -euo pipefail
test "$#" = 2
test "$(uname -m)" = x86_64
output=$1
refresh=$2
recipe=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
sh "$recipe/fresh_vendor.sh" "$refresh"
apk --no-network --repositories-file /dev/null info --installed apk-tools=3.0.9-r0 abuild=3.17.0-r0 >/dev/null
. "$recipe/signing_setup.sh"
mkdir -p /work/rav1e "$output"
cp "$recipe"/APKBUILD "$recipe"/*.patch "$recipe"/guard.rb "$recipe"/inputs.json /work/rav1e/
chown -R builder:abuild /work
# Only path references are inherited; no key bytes enter arguments or layers.
# Dependencies are preinstalled; normal checking fails on missing inputs without
# requiring abuild's setuid dependency installer under no-new-privileges.
su -p builder -s /bin/sh -c 'cd /work/rav1e && PATH="$MIRU_BUILDER_PATH" abuild -P /work/packages' 2>&1 | tee /work/rav1e-build.log
grep -Fx RAV1E_UPSTREAM_WORKSPACE_TESTS_PASSED /work/rav1e-build.log
cp /work/packages/*/x86_64/rav1e-libs-0.8.1_p20261129-r0.apk "$output/"
cp "$PACKAGER_PUBKEY" "$output/miru-rav1e.rsa.pub"
bash "$recipe/qualify.sh" "$output"
ruby -rjson -rdigest - "$recipe" "$output" "$refresh" <<'RUBY'
recipe, output, refresh = ARGV
inputs = JSON.parse(File.read(File.join(recipe, "inputs.json")))
package = "rav1e-libs-#{inputs.fetch('local_version')}.apk"
manifest = inputs.merge("kind" => "miru-local-rav1e-rebuild", "package" => package,
  "refresh" => refresh, "package_sha256" => Digest::SHA256.file(File.join(output, package)).hexdigest,
  "public_key_sha256" => Digest::SHA256.file(File.join(output, "miru-rav1e.rsa.pub")).hexdigest,
  "recipe_sha256" => Digest::SHA256.file(File.join(recipe, "APKBUILD")).hexdigest,
  "signing_type" => "RSA256",
  "qualification_sha256" => Digest::SHA256.file(File.join(output, "qualification.json")).hexdigest,
  "complete_abi_qualification" => "UNKNOWN", "native_scan" => "REQUIRED")
File.write(File.join(output, "provenance.json"), JSON.pretty_generate(manifest) + "\n")
RUBY
