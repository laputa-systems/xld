#!/bin/sh
# Builds the pinned XSH runtime crate object closure for the static-link feasibility fixture.
# Usage: TARGET=aarch64|x86_64 sh prepare.sh [--update] [--force]
# Proposal for xld dev/runtime-fixture/prepare.sh: the target is an env variable with the
# original aarch64 default, and the x86_64 tools use the pinned image's x86_64 std.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
XSH_COMMIT=8f648bcc3551b26326f8e20861a6cd7dae66917b
XSH_IMAGE_ID=sha256:b95d844cc19c1534c80a0ee1908537fca29b9f972cf1dce8d36491669491d80f
IMAGE=${XSH_TEST_IMAGE:-xsh-test:latest}
TARGET=${TARGET:-aarch64}
case "$TARGET" in
    aarch64) TRIPLE=aarch64-unknown-linux-musl RUSTFLAGS="-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=generic -C target-feature=+aes,+sha2,+crt-static" ;;
    x86_64) TRIPLE=x86_64-unknown-linux-musl RUSTFLAGS="-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=generic -C target-feature=+aes,+sha,+crt-static" ;;
    *) echo "prepare: unknown TARGET: $TARGET" >&2; exit 2 ;;
esac
UPPER=$(printf '%s' "$TARGET" | tr '[:lower:]' '[:upper:]')
WORK=$ROOT/.work/tmp/runtime-fixture
BUILD=$WORK/build-$TARGET
OBJECTS=$WORK/objects-$TARGET
CARGO_SRC=$WORK/xsh-src
CARGO_HOME=$WORK/cargo-home
if [ "$TARGET" = aarch64 ]; then
    MANIFEST=${MANIFEST:-$ROOT/dev/runtime-fixture/inputs.tsv}
else
    MANIFEST=${MANIFEST:-$ROOT/dev/runtime-fixture/inputs.$TARGET.tsv}
fi
HELPERS=${HELPERS:-$ROOT/dev/runtime-fixture}
UPDATE=0
FORCE=0
for argument in "$@"; do
    case "$argument" in
        --update) UPDATE=1 ;;
        --force) FORCE=1 ;;
        *) echo "prepare: unknown argument: $argument" >&2; exit 2 ;;
    esac
done

fail() { echo "prepare: $*" >&2; exit 1; }

if [ "$FORCE" -eq 0 ] && [ -f "$MANIFEST" ]; then
    if [ -d "$OBJECTS" ] && sh "$HELPERS/verify.sh" "$MANIFEST" "$OBJECTS" >/dev/null 2>&1; then
        echo "prepare: objects match $MANIFEST"
        exit 0
    fi
fi

common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
primary=
if [ -n "$common" ]; then primary=$(dirname -- "$common"); fi
if [ -n "${XSH_REPO:-}" ]; then
    XSH_SOURCE_REPO=$XSH_REPO
elif [ -n "$primary" ]; then
    XSH_SOURCE_REPO=$primary/../xsh
else
    XSH_SOURCE_REPO=$ROOT/../xsh
fi
registry=${CARGO_REGISTRY:-$HOME/.cargo/registry}
[ -d "$registry" ] || fail "cargo registry cache not found at $registry; set CARGO_REGISTRY"
[ -d "$XSH_SOURCE_REPO/.git" ] || fail "XSH checkout not found at $XSH_SOURCE_REPO; set XSH_REPO"
git -C "$XSH_SOURCE_REPO" cat-file -e "$XSH_COMMIT^{commit}" 2>/dev/null || fail "XSH commit $XSH_COMMIT is not in $XSH_SOURCE_REPO"
have=$(docker image inspect "$IMAGE" --format '{{.Id}}' 2>/dev/null || true)
if [ "$have" != "$XSH_IMAGE_ID" ]; then
    IMAGE="oci.17166969.xyz/xsh/test@$XSH_IMAGE_ID"
    have=$(docker image inspect "$IMAGE" --format '{{.Id}}' 2>/dev/null || true)
fi
[ "$have" = "$XSH_IMAGE_ID" ] || fail "pinned XSH test image $XSH_IMAGE_ID is not available locally (set XSH_TEST_IMAGE)"

command -v docker >/dev/null 2>&1 || fail "docker is required"
mkdir -p "$WORK" "$BUILD" "$CARGO_HOME"
rm -rf "$OBJECTS"

XSH_SOURCE=$XSH_SOURCE_REPO
head=$(git -C "$XSH_SOURCE_REPO" rev-parse HEAD)
dirty=$(git -C "$XSH_SOURCE_REPO" status --porcelain --untracked-files=no)
if [ "$head" != "$XSH_COMMIT" ] || [ -n "$dirty" ]; then
    rm -rf "$CARGO_SRC"
    mkdir -p "$CARGO_SRC"
    git -C "$XSH_SOURCE_REPO" archive "$XSH_COMMIT" >"$WORK/xsh-src.tar"
    tar -xf "$WORK/xsh-src.tar" -C "$CARGO_SRC"
    rm -f "$WORK/xsh-src.tar"
    find "$CARGO_SRC" -exec touch -t 200001010000 {} +
    XSH_SOURCE=$CARGO_SRC
fi

docker_run() {
    docker run --rm \
        -v "$XSH_SOURCE:/xsrc:ro" \
        -v "$registry:/cargo-registry:ro" \
        -v "$BUILD:/out" \
        -v "$CARGO_HOME:/cargo-home" \
        -v "$HELPERS:/helpers:ro" \
        -w /xsrc \
        -e CARGO_HOME=/cargo-home \
        -e CARGO_TARGET_DIR=/out/target \
        -e CARGO_NET_OFFLINE=true \
        -e CARGO_BUILD_RUSTC_WRAPPER= \
        -e CC=clang \
        -e AR=/usr/local/bin/llvm-ar \
        -e "CARGO_TARGET_${UPPER}_UNKNOWN_LINUX_MUSL_LINKER=$1" \
        -e "CARGO_TARGET_${UPPER}_UNKNOWN_LINUX_MUSL_RUSTFLAGS=$RUSTFLAGS" \
        -e CARGO_BUILD_JOBS="${FIXTURE_CARGO_JOBS:-4}" \
        -e FIXTURE_TARGET="$TARGET" \
        -e FIXTURE_TRIPLE="$TRIPLE" \
        "$IMAGE" sh -c 'ln -sfn /cargo-registry /cargo-home/registry; shift; exec "$@"' sh "$@"
}

echo "prepare: building selected XSH runtime crates for $TRIPLE with pinned Rust toolchain" >&2
docker_run clang /root/.cargo/bin/cargo build --locked --offline --profile verification --target "$TRIPLE" -p xsh-archive -p xsh-fs -p xsh-root -p graviola-cpu -p xsh-allocator -p xsh-registry --lib
echo "prepare: compiling fixture entry against the XSH runtime crates" >&2
docker run --rm -v "$BUILD:/out" -v "$HELPERS:/helpers:ro" -e FIXTURE_TARGET="$TARGET" -e FIXTURE_TRIPLE="$TRIPLE" "$IMAGE" sh /helpers/compile_entry.sh
rm -rf "$BUILD/objects.tar" "$BUILD/inputs.tsv"
echo "prepare: extracting object closure from rlibs, native archives and std" >&2
docker run --rm -v "$BUILD:/out" -v "$HELPERS:/helpers:ro" -e FIXTURE_TARGET="$TARGET" -e FIXTURE_TRIPLE="$TRIPLE" "$IMAGE" sh /helpers/extract.sh
mkdir -p "$OBJECTS"
tar -xf "$BUILD/objects.tar" -C "$OBJECTS"
rm -f "$BUILD/objects.tar"
{
    printf '# XSH runtime crate object closure for the static-link feasibility fixture\n'
    printf '# xsh commit %s\n' "$XSH_COMMIT"
    printf '# image %s\n' "$XSH_IMAGE_ID"
    printf '# rustc 1.102.0-nightly (5b7b37aef 2026-11-08), target %s\n' "$TRIPLE"
    printf '# profile verification (opt-level 2, lto false, codegen-units 64), precompiled std\n'
    printf '# excludes the xsh application crate; see docs/runtime-fixture.md\n'
    printf '# packages -p xsh-archive -p xsh-fs -p xsh-root -p graviola-cpu -p xsh-allocator -p xsh-registry\n'
    printf '# rustflags %s\n' "$RUSTFLAGS"
    cat "$BUILD/inputs.tsv"
} >"$WORK/inputs-$TARGET.tsv"
objects=$(awk -F '\t' '$1 == "obj" { n++ } END { print n + 0 }' "$WORK/inputs-$TARGET.tsv")
bytes=$(awk -F '\t' '$1 == "obj" { total += $3 } END { print total + 0 }' "$WORK/inputs-$TARGET.tsv")
echo "prepare: extracted $objects objects, $bytes bytes" >&2
if [ "$UPDATE" -eq 1 ]; then
    cp "$WORK/inputs-$TARGET.tsv" "$MANIFEST"
    echo "prepare: wrote $MANIFEST" >&2
else
    [ -f "$MANIFEST" ] || fail "manifest $MANIFEST is missing; run with --update to create it"
    diff -u "$MANIFEST" "$WORK/inputs-$TARGET.tsv" >&2 || fail "generated object closure differs from $MANIFEST"
    echo "prepare: generated closure matches $MANIFEST" >&2
fi
