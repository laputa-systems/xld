#!/bin/sh
# Runs in the pinned XSH image: extracts every object in the selected XSH runtime closure
# into /out/objects.tar and writes /out/inputs.tsv.
# Proposal for xld dev/runtime-fixture/extract.sh: the target follows FIXTURE_TRIPLE.
set -eu
TRIPLE=${FIXTURE_TRIPLE:-aarch64-unknown-linux-musl}
ROOT=/tmp/runtime-fixture-extract
rm -rf "$ROOT"
mkdir -p "$ROOT/objects"
: >"$ROOT/provenance.tsv"
: >"$ROOT/seen"
seq=0
extract_archive() {
    archive=$1
    origin=$2
    for member in $(llvm-ar t "$archive"); do
        case "$member" in
            *.o) ;;
            *) continue ;;
        esac
        tmp=$(mktemp "$ROOT/tmp.XXXXXX")
        llvm-ar p "$archive" "$member" >"$tmp"
        digest_line=$(sha256sum "$tmp")
        digest=${digest_line%% *}
        if grep -qx "$digest" "$ROOT/seen"; then
            rm -f "$tmp"
            continue
        fi
        printf '%s\n' "$digest" >>"$ROOT/seen"
        seq=$((seq + 1))
        safe=$(printf '%s' "$member" | tr -c 'A-Za-z0-9._-' '_')
        name="$(printf 'obj%05d' "$seq")_${safe}"
        mv "$tmp" "$ROOT/objects/$name"
        printf '%s\t%s\t%s\n' "$name" "$origin" "$member" >>"$ROOT/provenance.tsv"
    done
}
add_object() {
    source=$1
    origin=$2
    base=$3
    digest_line=$(sha256sum "$source")
    digest=${digest_line%% *}
    if grep -qx "$digest" "$ROOT/seen"; then
        return 0
    fi
    printf '%s\n' "$digest" >>"$ROOT/seen"
    seq=$((seq + 1))
    safe=$(printf '%s' "$base" | tr -c 'A-Za-z0-9._-' '_')
    name="$(printf 'obj%05d' "$seq")_${safe}"
    cp "$source" "$ROOT/objects/$name"
    printf '%s\t%s\t-\n' "$name" "$origin" >>"$ROOT/provenance.tsv"
}
find "/out/target/$TRIPLE/verification/build" -path '*/out/lib*.rlib' -type f >"$ROOT/rlibs.list"
LC_ALL=C sort -o "$ROOT/rlibs.list" "$ROOT/rlibs.list"
while IFS= read -r archive; do
    [ -n "$archive" ] || continue
    crate=$(basename "$(dirname "$(dirname "$(dirname "$archive")")")")
    extract_archive "$archive" "$crate/$(basename "$archive")"
done <"$ROOT/rlibs.list"
find "/out/target/$TRIPLE/verification/build" -path '*/out/lib*.a' -type f >"$ROOT/archives.list"
LC_ALL=C sort -o "$ROOT/archives.list" "$ROOT/archives.list"
while IFS= read -r archive; do
    [ -n "$archive" ] || continue
    crate=$(basename "$(dirname "$(dirname "$(dirname "$archive")")")")
    extract_archive "$archive" "$crate/$(basename "$archive")"
done <"$ROOT/archives.list"
found=0
find /out/entry-inputs -name '*.o' -type f >"$ROOT/entry.list"
LC_ALL=C sort -o "$ROOT/entry.list" "$ROOT/entry.list"
while IFS= read -r file; do
    [ -n "$file" ] || continue
    found=1
    add_object "$file" "entry.rs/$(basename "$(dirname "$file")")" "$(basename "$file")"
done <"$ROOT/entry.list"
[ "$found" -eq 1 ] || { echo "extract: /out/entry-inputs is missing" >&2; exit 1; }
toolchain=$(ls -d /root/.rustup/toolchains/nightly-2026-11-09-* | head -1)
rustlib=$toolchain/lib/rustlib/$TRIPLE/lib
for name in panic_abort std object memchr addr2line gimli cfg_if rustc_demangle std_detect hashbrown \
    rustc_std_workspace_alloc miniz_oxide adler2 unwind libc rustc_std_workspace_core alloc core compiler_builtins; do
    found=0
    for file in "$rustlib"/lib"$name"-*.rlib; do
        [ -f "$file" ] || continue
        found=1
        extract_archive "$file" "std/$(basename "$file")"
    done
    [ "$found" -eq 1 ] || { echo "extract: missing std rlib $name" >&2; exit 1; }
done
for file in crtbegin.o crtend.o; do
    if [ -f "$rustlib/$file" ]; then
        add_object "$rustlib/$file" "std/$file" "$file"
    elif [ -f "$rustlib/self-contained/$file" ]; then
        add_object "$rustlib/self-contained/$file" "std/self-contained/$file" "$file"
    else
        echo "extract: missing $rustlib/$file and self-contained/$file" >&2; exit 1
    fi
done
[ -f "$rustlib/self-contained/libunwind.a" ] || { echo "extract: missing $rustlib/self-contained/libunwind.a" >&2; exit 1; }
extract_archive "$rustlib/self-contained/libunwind.a" "std/self-contained/libunwind.a"
find "$ROOT/objects" -type f -name '*.o' >"$ROOT/objects.list"
LC_ALL=C sort -o "$ROOT/objects.list" "$ROOT/objects.list"
{
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        name=$(basename "$file")
        bytes=$(wc -c <"$file")
        digest_line=$(sha256sum "$file")
        digest=${digest_line%% *}
        provenance=$(awk -F '\t' -v name="$name" '$1 == name { if ($3 == "-") print $2; else print $2 "(" $3 ")"; exit }' "$ROOT/provenance.tsv")
        printf 'obj\t%s\t%s\t%s\t%s\n' "$name" "$bytes" "$digest" "$provenance"
    done <"$ROOT/objects.list"
} > /out/inputs.tsv
tar -C "$ROOT/objects" -cf /out/objects.tar .
rm -rf "$ROOT"
