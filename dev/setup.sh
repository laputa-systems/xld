#!/bin/sh
# Prepares .work in this checkout: the pinned xsh/xsht pair and the donor's source for reading.
# The primary checkout holds them; other worktrees link to it.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)
SHARED=$(dirname -- "$common")/.work
. "$ROOT/dev/pins.sh"

fail() { echo "setup: $*" >&2; exit 1; }

system=$(uname -s)-$(uname -m)
case "$system" in
    Darwin-arm64) TARGET=aarch64-apple-darwin ;;
    Linux-aarch64) TARGET=aarch64-linux-musl ;;
    Linux-x86_64) TARGET=x86_64-linux-musl ;;
    *) fail "no pinned tools for $system" ;;
esac

mkdir -p "$SHARED/tools" "$SHARED/src" "$SHARED/tmp" "$ROOT/.work/tmp"
LOCK=$SHARED/setup.lock
waited=0
until mkdir "$LOCK" 2>/dev/null; do
    waited=$((waited + 1))
    [ "$waited" -lt 300 ] || fail "another setup holds $LOCK; remove it if none is running"
    sleep 1
done
trap 'rmdir "$LOCK"' EXIT
trap 'exit 1' HUP INT TERM

for tool in xsh xsht; do
    if [ "$tool" = xsh ]; then section=targets.$TARGET; else section=$tool.$TARGET; fi
    want=$(pin "$section" sha256)
    url=$(pin "$section" url)
    [ -n "$want" ] || fail "tools.toml has no digest for $section"
    have=
    if [ -f "$SHARED/tools/$tool" ]; then have=$(digest "$SHARED/tools/$tool"); fi
    if [ "$have" != "$want" ]; then
        curl -fsSL -o "$SHARED/tools/$tool.new" "$url"
        have=$(digest "$SHARED/tools/$tool.new")
        [ "$have" = "$want" ] || { rm -f "$SHARED/tools/$tool.new"; fail "$tool digest mismatch"; }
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
have=$(git -C "$SHARED/src/mold" rev-parse HEAD)
[ "$have" = "$DONOR_COMMIT" ] || fail "the donor source is not at the pinned commit"

if [ "$SHARED" != "$ROOT/.work" ]; then
    for name in tools src; do ln -sfn "$SHARED/$name" "$ROOT/.work/$name"; done
fi
echo "setup: ready ($TARGET, donor $DONOR_COMMIT)"
