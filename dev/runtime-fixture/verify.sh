#!/bin/sh
# Verifies prepared objects against the committed manifest on the host.
# Usage: sh dev/runtime-fixture/verify.sh MANIFEST OBJECTS_DIR
set -eu
manifest=$1
objects=$2
n=$(awk -F '\t' '$1 == "obj" { n++ } END { print n + 0 }' "$manifest")
total=$(awk -F '\t' '$1 == "obj" { total += $3 } END { print total + 0 }' "$manifest")
[ "$n" -gt 0 ] || { echo "verify: manifest has no objects" >&2; exit 1; }
tmp=$(mktemp "$objects/.verify.XXXXXX")
trap 'rm -f "$tmp"' EXIT HUP INT TERM
awk -F '\t' -v dir="$objects" '$1 == "obj" { printf "%s  %s/%s\n", $4, dir, $2 }' "$manifest" >"$tmp"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c "$tmp" >/dev/null || exit 1
else
    shasum -a 256 -c "$tmp" >/dev/null || exit 1
fi
echo "verify: $n objects, $total bytes"
