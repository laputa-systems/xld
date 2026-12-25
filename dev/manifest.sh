#!/bin/sh
# Regenerates conformance/cases.tsv: one row per donor ELF test, triaged mechanically into a gate or excluded with a reason.
# candidate-* rows name the gate that will own the case; a case becomes required only when a gate freezes it.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DONOR=$ROOT/.work/src/mold
REV=$(git -C "$DONOR" rev-parse HEAD)
[ -d "$DONOR/tests/elf" ] || { echo "manifest: run dev/setup.sh first" >&2; exit 1; }

sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi; }

printf '# id\tdonor_revision\tpath\tsha256\tfeature\tdisposition\treason\n'
cd "$DONOR"
git ls-tree -r --name-only "$REV" tests/elf | LC_ALL=C sort | while read -r path; do
    case "$path" in *.sh) ;; *) continue ;; esac
    name=${path##*/}
    id=elf:${name%.sh}
    hash=$(sum "$path")
    hash=${hash%% *}
    if grep -q -E -e '-flto|-fuse-linker-plugin|-plugin' "$path"; then lto=1; else lto=0; fi
    if grep -q -E -e '-shared|\.so|dlopen|-pie|LD_LIBRARY|-Wl,-dynamic|-rpath|--dynamic|-Wl,-z,|-fPIC' "$path"; then dynamic=1; else dynamic=0; fi
    case "$name" in
        arch-aarch64-*) arch=arm64 ;;
        arch-x86_64-*) arch=amd64 ;;
        arch-*) arch=other ;;
        *) arch=any ;;
    esac
    if [ "$arch" = other ]; then
        feature=arch-other; disposition=excluded; reason="architecture outside the initial amd64 and arm64 scope"
    elif [ "$lto" = 1 ] || case "$name" in *lto*|*plugin*) true ;; *) false ;; esac; then
        feature=lto; disposition=excluded; reason="LTO and linker plugins are not claimed until a compiler plugin contract is separately qualified"
    elif grep -q -E 'is_musl && skip|\$MACHINE = \$\(uname -m\) \] \|\| skip' "$path" && grep -q 'is_musl && skip' "$path"; then
        feature=musl-skipped; disposition=excluded; reason="the donor skips this case on musl, the first target"
    elif [ "$dynamic" = 1 ]; then
        feature=dynamic-$arch; disposition=candidate-dynamic; reason="dynamic gate candidate (shared objects, PIE, dynamic flags or -fPIC); not frozen as required"
    else
        feature=static-$arch; disposition=candidate-static; reason="static gate candidate; not frozen as required"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$REV" "$path" "$hash" "$feature" "$disposition" "$reason"
done
