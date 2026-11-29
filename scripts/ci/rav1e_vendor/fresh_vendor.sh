#!/bin/sh
set -eu
test "$#" = 1
case "$1" in ''|*[!0-9-]*) echo 'A new run-attempt refresh identifier is required' >&2; exit 1;; esac
directory=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
# The qualification caller also uses Docker --no-cache and a unique run-attempt ARG.
apk --no-cache update
apk --no-network --repositories-file /dev/null info -v > "$scratch/installed"
apk policy rav1e-libs > "$scratch/policy"
ruby "$directory/guard.rb" vendor "$scratch/installed" "$scratch/policy"
printf 'Vendor guard passed for refresh %s\n' "$1"
