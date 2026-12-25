#!/bin/sh
# Runs in the pinned XSH image: compiles entry.rs against the built XSH runtime crates
# and captures the allocator shim object rustc synthesizes for a normal stub link.
set -eu
ROOT=/tmp/runtime-fixture-search
rm -rf "$ROOT" /out/entry-inputs /out/stub-inputs /out/entry.o /out/entry-linked /out/stub-linked
mkdir -p "$ROOT/deps"
find /out/target/aarch64-unknown-linux-musl/verification/build -type f \
    \( -name 'lib*.rlib' -o -name 'lib*.rmeta' \) >"$ROOT/deps.list"
LC_ALL=C sort -o "$ROOT/deps.list" "$ROOT/deps.list"
while IFS= read -r file; do
    [ -n "$file" ] || continue
    ln -sfn "$file" "$ROOT/deps/$(basename "$file")"
done <"$ROOT/deps.list"
archive=
for file in /out/target/aarch64-unknown-linux-musl/verification/build/xsh-archive/*/out/libxsh_archive-*.rmeta; do
    [ -f "$file" ] || continue
    archive=$file
    break
done
cpu=
for file in /out/target/aarch64-unknown-linux-musl/verification/build/graviola-cpu/*/out/libgraviola_cpu-*.rmeta; do
    [ -f "$file" ] || continue
    cpu=$file
    break
done
[ -n "$archive" ] && [ -n "$cpu" ] || { echo "compile_entry: missing XSH runtime crate rlib" >&2; exit 1; }
rustc=/root/.rustup/toolchains/nightly-2026-11-09-aarch64-unknown-linux-musl/bin/rustc
"$rustc" --edition=2024 --crate-name runtime_fixture --crate-type bin --emit=obj \
    --target aarch64-unknown-linux-musl \
    -C opt-level=2 -C panic=immediate-abort -C strip=debuginfo -C metadata=runtime_fixture \
    -C target-cpu=generic -C target-feature=+aes,+sha2,+crt-static \
    -Zlocation-detail=none -Zunstable-options \
    -L "dependency=$ROOT/deps" --extern "xsh_archive=$archive" --extern "graviola_cpu=$cpu" \
    /helpers/entry.rs -o "$ROOT/entry.o"
"$rustc" --edition=2024 --crate-name runtime_fixture_stub --crate-type bin \
    --target aarch64-unknown-linux-musl -C opt-level=0 -C strip=debuginfo -C metadata=runtime_fixture_stub \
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
