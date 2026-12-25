#!/bin/sh
# Prepares .work: the digest-verified xsh/xsht pair from tools.toml and the donor mold checkout at the commit in sources.lock.json.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SHARED=$ROOT/.work

fail() { echo "setup: $*" >&2; exit 1; }

digest() {
    sum=$(PATH="$PATH:/sbin" sha256sum "$1" 2>/dev/null) || sum=$(shasum -a 256 "$1") || return 1
    echo "${sum%% *}"
}

case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) TARGET=aarch64-apple-darwin ;;
    Linux-aarch64) TARGET=aarch64-linux-musl ;;
    Linux-x86_64) TARGET=x86_64-linux-musl ;;
    *) fail "no pinned tools for $(uname -s) $(uname -m)" ;;
esac

pin() {
    awk -v section="[$1]" -v key="$2" '$0 == section { on = 1; next } /^\[/ { on = 0 } on && $1 == key { gsub(/"/, "", $3); print $3 }' "$ROOT/tools.toml"
}

DONOR_COMMIT=$(awk '/"name": "mold"/ { on = 1 } on && /"commit"/ { gsub(/[",]/, "", $2); print $2; exit }' "$ROOT/sources.lock.json")
[ -n "$DONOR_COMMIT" ] || fail "sources.lock.json has no mold commit"

mkdir -p "$SHARED/tools" "$SHARED/src" "$SHARED/tmp"

for tool in xsh xsht; do
    if [ "$tool" = xsh ]; then section=targets.$TARGET; else section=$tool.$TARGET; fi
    want=$(pin "$section" sha256)
    [ -n "$want" ] || fail "tools.toml has no digest for $section"
    if [ ! -f "$SHARED/tools/$tool" ] || [ "$(digest "$SHARED/tools/$tool")" != "$want" ]; then
        curl -fsSL -o "$SHARED/tools/$tool.new" "$(pin "$section" url)"
        [ "$(digest "$SHARED/tools/$tool.new")" = "$want" ] || { rm -f "$SHARED/tools/$tool.new"; fail "$tool digest mismatch"; }
        chmod 755 "$SHARED/tools/$tool.new"
        mv "$SHARED/tools/$tool.new" "$SHARED/tools/$tool"
    fi
done

if [ ! -d "$SHARED/src/mold" ]; then
    rm -rf "$SHARED/src/mold.new"
    git clone -q --filter=blob:none https://github.com/rui314/mold "$SHARED/src/mold.new"
    git -C "$SHARED/src/mold.new" checkout -q "$DONOR_COMMIT"
    mv "$SHARED/src/mold.new" "$SHARED/src/mold"
fi
[ "$(git -C "$SHARED/src/mold" rev-parse HEAD)" = "$DONOR_COMMIT" ] || fail "donor mold is not at the pinned commit"
echo "setup: ready ($TARGET, donor $DONOR_COMMIT)"
