#!/bin/sh
set -eu
test "$#" = 3
package=$1
keys=$2
expected_sha256=$3
directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ruby -rdigest -e 'p, k, digest = ARGV; abort "Unsafe package/keyring" unless File.file?(p) && !File.symlink?(p) && File.directory?(k) && !File.symlink?(k) && Dir.children(k) == ["miru-rav1e.rsa.pub"] && File.file?(File.join(k, "miru-rav1e.rsa.pub")) && !File.symlink?(File.join(k, "miru-rav1e.rsa.pub")); abort "Package checksum mismatch" unless digest.match?(/\A[0-9a-f]{64}\z/) && Digest::SHA256.file(p).hexdigest == digest' "$package" "$keys" "$expected_sha256"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
apk --no-network --repositories-file /dev/null info -v > "$scratch/before"
apk --no-network --repositories-file /dev/null --keys-dir "$keys" --no-cache add "$package"
apk --no-network --repositories-file /dev/null info -v > "$scratch/after"
ruby "$directory/guard.rb" freeze "$scratch/before" "$scratch/after"
