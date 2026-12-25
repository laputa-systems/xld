#!/bin/sh
# Regenerates conformance/cases.tsv: one row per donor ELF test, with mechanical exclusions. Rows marked unclassified are not admitted until triaged into a gate.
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
    case "$name" in
        arch-aarch64-*) feature=arch-arm64; disposition=unclassified; reason="arm64 case, unadmitted until triaged" ;;
        arch-x86_64-*) feature=arch-amd64; disposition=unclassified; reason="amd64 case, unadmitted until triaged" ;;
        arch-*) feature=arch-other; disposition=excluded; reason="architecture outside the initial amd64 and arm64 scope" ;;
        *lto*|*plugin*) feature=lto; disposition=excluded; reason="LTO and linker plugins are not claimed until a compiler plugin contract is separately qualified" ;;
        *) feature=generic; disposition=unclassified; reason="generic case, unadmitted until triaged" ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$REV" "$path" "$hash" "$feature" "$disposition" "$reason"
done
