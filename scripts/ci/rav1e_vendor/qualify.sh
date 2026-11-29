#!/bin/bash
# Executed only in the disposable real-package container, never in production.
set -euo pipefail
test "$#" = 1
output=$1
recipe=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
grep -Fx RAV1E_UPSTREAM_WORKSPACE_TESTS_PASSED /work/rav1e-build.log
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/keys"
cp "$output/miru-rav1e.rsa.pub" "$scratch/keys/miru-rav1e.rsa.pub"
vendor_dev=$scratch/rav1e-dev-0.8.1-r0.apk
curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
  --connect-timeout 10 --max-time 30 --output "$vendor_dev" \
  https://dl-cdn.alpinelinux.org/alpine/v3.24/community/x86_64/rav1e-dev-0.8.1-r0.apk
ruby -rjson -rdigest -e 'pins = JSON.parse(File.read(ARGV[0])); abort "Vendor header package changed" unless Digest::SHA256.file(ARGV[1]).hexdigest == pins.fetch("vendor_dev_sha256")' "$recipe/inputs.json" "$vendor_dev"
apk --no-network --repositories-file /dev/null verify "$vendor_dev"
cp /usr/lib/librav1e.so.0.8.1 "$scratch/vendor.so"
member=usr/include/rav1e/rav1e.h
test "$(tar -tzf "$vendor_dev" | grep -Fxc "$member")" = 1
tar -xOf "$vendor_dev" "$member" > "$scratch/vendor.h"
package=$output/rav1e-libs-0.8.1_p20261129-r0.apk
digest=$(sha256sum "$package" | cut -d ' ' -f 1)
tar -tzf "$package" | grep -Fx '.SIGN.RSA256.miru-rav1e.rsa.pub'
sh "$recipe/offline_install.sh" "$package" "$scratch/keys" "$digest"
local_dev=(/work/packages/*/x86_64/rav1e-dev-0.8.1_p20261129-r0.apk)
test "${#local_dev[@]}" = 1
apk --no-network --repositories-file /dev/null --keys-dir "$scratch/keys" verify "${local_dev[0]}"
test "$(tar -tzf "${local_dev[0]}" | grep -Fxc "$member")" = 1
tar -xOf "${local_dev[0]}" "$member" > "$scratch/local.h"
test -s "$scratch/vendor.h"
diff -u "$scratch/vendor.h" "$scratch/local.h"
for flavor in vendor local; do
  library=$scratch/vendor.so
  if test "$flavor" = local; then library=/usr/lib/librav1e.so.0.8.1; fi
  soname=$(readelf --dynamic "$library" | sed -n 's/.*(SONAME).*\[\([^]]*\)\].*/\1/p')
  test "$soname" = librav1e.so.0.8
  printf '%s SONAME=%s\n' "$flavor" "$soname"
  nm --dynamic --defined-only --format=posix "$library" | awk '{ print $1, $2 }' | LC_ALL=C sort > "$scratch/$flavor.exports"
  test -s "$scratch/$flavor.exports"
done
printf 'Vendor exports:\n'
cat "$scratch/vendor.exports"
printf 'Local exports:\n'
cat "$scratch/local.exports"
diff -u "$scratch/vendor.exports" "$scratch/local.exports"
ldd /usr/bin/ffmpeg | grep -F librav1e.so.0.8
ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i testsrc2=size=64x64:rate=2 \
  -frames:v 2 -an -c:v librav1e -speed 10 -threads 1 -f ivf "$scratch/encoded.ivf"
test "$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of csv=p=0 "$scratch/encoded.ivf")" = av1
ffmpeg -nostdin -hide_banner -loglevel error -c:v libdav1d -i "$scratch/encoded.ivf" \
  -frames:v 2 -pix_fmt yuv420p -f rawvideo "$scratch/decoded.yuv"
test "$(stat -c %s "$scratch/decoded.yuv")" = 12288
ruby -rjson -rdigest - "$scratch" "$output" <<'RUBY'
scratch, output = ARGV
sha = ->(path) { Digest::SHA256.file(path).hexdigest }
proof = {"upstream_workspace_tests" => "passed", "soname" => "librav1e.so.0.8",
  "headers" => "identical", "dynamic_exports" => "identical",
  "header_sha256" => sha.call(File.join(scratch, "local.h")),
  "exports_sha256" => sha.call(File.join(scratch, "local.exports")),
  "vendor_library_sha256" => sha.call(File.join(scratch, "vendor.so")),
  "local_library_sha256" => sha.call("/usr/lib/librav1e.so.0.8.1"),
  "runtime_apk_inventory_sha256" => sha.call("/vendor-runtime-apk.txt"),
  "encoded_codec" => "av1", "decoded_frames" => 2, "decoded_bytes" => 12288,
  "complete_abi_or_dlopen_coverage" => "UNKNOWN"}
File.write(File.join(output, "qualification.json"), JSON.pretty_generate(proof) + "\n")
puts "RAV1E_QUALIFICATION " + proof.to_json
RUBY
