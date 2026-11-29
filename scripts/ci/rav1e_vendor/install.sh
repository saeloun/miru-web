#!/bin/sh
set -eu
test "$#" = 2
distribution=$1
keys=$2
directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ruby -rjson -rdigest - "$directory" "$distribution" <<'RUBY'
directory, distribution = ARGV
inputs = JSON.parse(File.read(File.join(directory, "inputs.json")))
require File.join(directory, "guard")
manifest = JSON.parse(File.read(File.join(distribution, "provenance.json")))
abort "Provenance inputs changed" unless inputs.all? { |key, value| manifest[key] == value }
abort "Unexpected provenance" unless manifest["kind"] == "miru-local-rav1e-rebuild" && manifest["signing_type"] == "RSA256" && manifest["package"] == "rav1e-libs-#{inputs.fetch('local_version')}.apk"
public_key_path = File.join(distribution, "miru-rav1e.rsa.pub")
abort "Public key changed" unless File.file?(public_key_path) && !File.symlink?(public_key_path) && Digest::SHA256.file(public_key_path).hexdigest == manifest.fetch("public_key_sha256")
qualification = File.join(distribution, "qualification.json")
abort "Unsafe qualification receipt" unless File.file?(qualification) && !File.symlink?(qualification) && File.size(qualification) <= 65536
inventory = IO.popen(["apk", "--no-network", "--repositories-file", "/dev/null", "info", "-v"], &:read)
abort "Package inventory failed" unless $?.success?
Rav1eVendor.qualification(manifest, File.read(qualification), inventory)
RUBY
cp "$distribution/miru-rav1e.rsa.pub" "$keys/miru-rav1e.rsa.pub"
digest=$(ruby -rjson -e 'puts JSON.parse(File.read(ARGV.fetch(0))).fetch("package_sha256")' "$distribution/provenance.json")
sh "$directory/offline_install.sh" "$distribution/rav1e-libs-0.8.1_p20261129-r0.apk" "$keys" "$digest"
ruby -rjson -rdigest -e 'proof = JSON.parse(File.read(ARGV[0])); abort "Installed bytes differ from qualified library" unless Digest::SHA256.file("/usr/lib/librav1e.so.0.8.1").hexdigest == proof.fetch("local_library_sha256")' "$distribution/qualification.json"
apk --no-network --repositories-file /dev/null info --who-owns /usr/lib/librav1e.so.0.8.1 | grep -F rav1e-libs-0.8.1_p20261129-r0
