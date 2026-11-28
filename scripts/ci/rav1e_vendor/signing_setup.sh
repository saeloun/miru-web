#!/bin/sh
# Sourced only inside a future build/fixture RUN with this tmpfs mount.
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
key_root=/run/miru-rav1e-keys
test "$(stat -f -c %T "$key_root")" = tmpfs
ruby "$recipe/guard.rb" mount /proc/mounts
mkdir -p "$key_root/user" "$key_root/bin" "$key_root/index-keys"
chmod 711 "$key_root"
chmod 700 "$key_root/user"
chmod 755 "$key_root/bin" "$key_root/index-keys"
cp "$recipe/abuild-sign" "$key_root/bin/abuild-sign"
chmod 755 "$key_root/bin/abuild-sign"
export ABUILD_USERDIR="$key_root/user"
export PACKAGER='Miru experimental native rebuild <native-build@invalid.example>'
# No -a/-i: neither user configuration nor global trust is changed.
abuild-keygen -n -q -b 4096 >/dev/null
set -- "$ABUILD_USERDIR"/*.rsa
test "$#" = 1 && test -f "$1"
mv "$1" "$key_root/signing.rsa"
mv "$1.pub" "$key_root/miru-rav1e.rsa.pub"
chmod 600 "$key_root/signing.rsa"
export PACKAGER_PRIVKEY="$key_root/signing.rsa"
export PACKAGER_PUBKEY="$key_root/miru-rav1e.rsa.pub"
cp "$PACKAGER_PUBKEY" "$key_root/index-keys/miru-rav1e.rsa.pub"
chmod 644 "$PACKAGER_PUBKEY" "$key_root/index-keys/miru-rav1e.rsa.pub"
cp "$recipe/abuild-apk-index" "$key_root/bin/abuild-apk-index"
chmod 755 "$key_root/bin/abuild-apk-index"
chown 0:0 "$key_root" "$key_root/bin" "$key_root/index-keys" \
  "$key_root/bin/abuild-sign" "$key_root/bin/abuild-apk-index" \
  "$PACKAGER_PUBKEY" "$key_root/index-keys/miru-rav1e.rsa.pub"
chown -R builder:abuild "$ABUILD_USERDIR"
chown builder:abuild "$PACKAGER_PRIVKEY"
export APK="$key_root/bin/abuild-apk-index"
export MIRU_BUILDER_PATH="$key_root/bin:$PATH"
# Direct execution must succeed; PATH search can skip a noexec adapter.
"$key_root/bin/abuild-sign" --installed
