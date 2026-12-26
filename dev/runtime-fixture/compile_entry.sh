#!/bin/sh
# Runs in the pinned XSH image: compiles entry.rs against the built XSH runtime crates
# and captures the allocator shim object rustc synthesizes for a normal stub link.
# Proposal for xld dev/runtime-fixture/compile_entry.sh: target follows FIXTURE_TARGET/FIXTURE_TRIPLE.
set -eu
TARGET=${FIXTURE_TARGET:-aarch64}
TRIPLE=${FIXTURE_TRIPLE:-aarch64-unknown-linux-musl}
case "$TARGET" in
    aarch64) FEATURES=+aes,+sha2,+crt-static ;;
    x86_64) FEATURES=+aes,+sha,+crt-static ;;
    *) echo "compile_entry: unknown target $TARGET" >&2; exit 2 ;;
esac
ROOT=/tmp/runtime-fixture-search
rm -rf "$ROOT" /out/entry-inputs /out/stub-inputs /out/entry.o /out/entry-linked /out/stub-linked
mkdir -p "$ROOT/deps"
find "/out/target/$TRIPLE/verification/build" -type f \
    \( -name 'lib*.rlib' -o -name 'lib*.rmeta' \) >"$ROOT/deps.list"
LC_ALL=C sort -o "$ROOT/deps.list" "$ROOT/deps.list"
while IFS= read -r file; do
    [ -n "$file" ] || continue
    ln -sfn "$file" "$ROOT/deps/$(basename "$file")"
done <"$ROOT/deps.list"
archive=
for file in /out/target/$TRIPLE/verification/build/xsh-archive/*/out/libxsh_archive-*.rmeta; do
    [ -f "$file" ] || continue
    archive=$file
    break
done
cpu=
for file in /out/target/$TRIPLE/verification/build/graviola-cpu/*/out/libgraviola_cpu-*.rmeta; do
    [ -f "$file" ] || continue
    cpu=$file
    break
done
[ -n "$archive" ] && [ -n "$cpu" ] || { echo "compile_entry: missing XSH runtime crate rlib for $TRIPLE" >&2; exit 1; }
host_toolchain=$(ls -d /root/.rustup/toolchains/nightly-2026-11-09-* | head -1)
rustc="$host_toolchain/bin/rustc"
"$rustc" --edition=2024 --crate-name runtime_fixture --crate-type bin --emit=obj \
    --target "$TRIPLE" \
    -C opt-level=2 -C panic=immediate-abort -C strip=debuginfo -C metadata=runtime_fixture \
    -C target-cpu=generic -C "target-feature=$FEATURES" \
    -Zlocation-detail=none -Zunstable-options \
    -L "dependency=$ROOT/deps" --extern "xsh_archive=$archive" --extern "graviola_cpu=$cpu" \
    /helpers/entry.rs -o "$ROOT/entry.o"
"$rustc" --edition=2024 --crate-name runtime_fixture_stub --crate-type bin \
    --target "$TRIPLE" -C opt-level=0 -C strip=debuginfo -C metadata=runtime_fixture_stub \
    -C linker=/helpers/capture_entry_linker.sh /helpers/stub.rs -o "$ROOT/stub-linked"
mkdir -p /out/entry-inputs
mv "$ROOT/entry.o" /out/entry-inputs/entry.o
for file in /out/stub-inputs/*symbols.o; do
    [ -f "$file" ] || continue
    cp "$file" /out/entry-inputs/symbols.o
done
for file in /out/stub-inputs/*.o; do
    [ -f "$file" ] || continue
    symbols=$(llvm-nm "$file")
    case "$symbols" in
        *" T "*___rust_no_alloc_shim_is_unstable_v2*) cp "$file" /out/entry-inputs/allocator.o ;;
    esac
done
[ -f /out/entry-inputs/symbols.o ] || { echo "compile_entry: symbols.o was not captured" >&2; exit 1; }
[ -f /out/entry-inputs/allocator.o ] || { echo "compile_entry: allocator shim object was not captured" >&2; exit 1; }
rm -rf "$ROOT"
