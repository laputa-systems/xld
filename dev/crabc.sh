#!/bin/sh
# Qualification for the Crabc static sysroot pinned in crabc.lock: verifies the pinned archive and
# XSH release receipts, then runs dev/lab/crabc.xsh in the lab on the host's native target.
# Usage: sh dev/crabc.sh [pins]
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
. "$ROOT/dev/pins.sh"

case "$(uname -m)" in
    arm64 | aarch64) triple=aarch64-unknown-linux-musl ;;
    x86_64) triple=x86_64-unknown-linux-musl ;;
    *) echo "crabc: no qualification for $(uname -m)" >&2; exit 2 ;;
esac

crabc_pin() {
    awk -v section="[$1]" -v key="$2" '$0 == section { on = 1; next } /^\[/ { on = 0 } on && $1 == key { gsub(/"/, "", $3); print $3 }' "$ROOT/crabc.lock"
}

url=$(crabc_pin "crabc.$triple" url)
size=$(crabc_pin "crabc.$triple" size)
sha=$(crabc_pin "crabc.$triple" sha256)
receipt_url=$(crabc_pin receipts url)
receipt_size=$(crabc_pin receipts size)
receipt_sha=$(crabc_pin receipts sha256)
for value in "$url" "$size" "$sha" "$receipt_url" "$receipt_size" "$receipt_sha"; do
    [ -n "$value" ] || { echo "crabc: crabc.lock is missing a pin for $triple" >&2; exit 1; }
done

pins() {
    printf 'crabc: %s %s B %s %s\n' "$triple" "$size" "$sha" "$url"
    printf 'crabc: receipts %s B %s %s\n' "$receipt_size" "$receipt_sha" "$receipt_url"
}

case "${1:-}" in
    pins)
        pins
        exit 0
        ;;
    "")
        ;;
    *)
        echo "usage: sh dev/crabc.sh [pins]" >&2
        exit 2
        ;;
esac

mkdir -p .work/tmp .work/crabc
fetch() {
    what=$1 destination=$2 want_size=$3 want_sha=$4 source=$5
    have_size=
    have_sha=
    if [ -f "$destination" ]; then
        have_size=$(wc -c <"$destination" | tr -d ' ')
        have_sha=$(digest "$destination")
    fi
    if [ "$have_size" = "$want_size" ] && [ "$have_sha" = "$want_sha" ]; then
        return
    fi
    echo "crabc: fetching $what" >&2
    curl -fsSL --retry 3 -o "$destination.new" "$source"
    got_size=$(wc -c <"$destination.new" | tr -d ' ')
    got_sha=$(digest "$destination.new")
    if [ "$got_size" != "$want_size" ] || [ "$got_sha" != "$want_sha" ]; then
        rm -f "$destination.new"
        echo "crabc: $what is $got_size B with SHA-256 $got_sha; crabc.lock pins $want_size B with $want_sha" >&2
        exit 1
    fi
    mv "$destination.new" "$destination"
}

archive=".work/crabc/crabc-static-$triple.tar.xz"
receipt=".work/crabc/crabc-sysroot-receipts.json"
fetch "Crabc static archive" "$archive" "$size" "$sha" "$url"
fetch "XSH release receipts" "$receipt" "$receipt_size" "$receipt_sha" "$receipt_url"

revision=$(git rev-parse HEAD 2>/dev/null || echo unknown)
out=".work/tmp/crabc-receipts-$triple.tsv"
sh dev/lab.sh xsh /xld/dev/lab/crabc.xsh -- "$triple" "$revision" /xld/crabc.lock \
    "/xld/.work/crabc/crabc-sysroot-receipts.json" /xld/conformance/crabc.tsv /xld \
    "/xld/$archive" "/xld/$out"
printf 'crabc: receipts in %s\n' "$out"
