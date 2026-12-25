#!/bin/sh
# Proves that each part of the judge rejects what it exists to reject. Run after changing anything under dev/ or conformance/.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .work/tmp
work=$(mktemp -d .work/tmp/controls.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
export PATH="$ROOT/.work/tools:$PATH"

rejects() {
    label=$1
    shift
    if "$@" >"$work/out" 2>&1; then echo "controls: accepted: $label" >&2; exit 1; fi
    echo "controls: rejected: $label"
}
accepts() {
    label=$1
    shift
    "$@" >"$work/out" 2>&1 || { cat "$work/out" >&2; echo "controls: refused: $label" >&2; exit 1; }
}
tab=$(printf '\t')

# Scoring: one recorded pass, one excluded case.
printf 'ladder/a\tm\taa\tladder\t\nladder/b\tm\tbb\texcluded\twhy\n' >"$work/cases"
printf 'ladder/a\tm\tnative\n' >"$work/passing"
printf 'ladder/a\tm\tnative\tpass\taa\t\nladder/b\tm\tnative\tpass\tbb\t\n' >"$work/good"
score() { awk -v mode="$1" -f dev/score.awk "$work/cases" "$work/passing" "$2"; }
accepts "an unchanged score" score ratchet "$work/good"
sed "s/pass${tab}aa/fail${tab}aa/" "$work/good" >"$work/bad"
rejects "a lost pass" score ratchet "$work/bad"
grep -v 'ladder/a' "$work/good" >"$work/bad"
rejects "a case that disappeared" score ratchet "$work/bad"
sed "s/${tab}aa/${tab}cc/" "$work/good" >"$work/bad"
rejects "an edited case" score ratchet "$work/bad"
sed 's,ladder/a,ladder/new,' "$work/good" >"$work/bad"
rejects "a case that was never frozen" score ratchet "$work/bad"
rejects "an excluded case offered as proof" score require "$work/good"
score record "$work/good" >"$work/out"
if grep -q 'ladder/b' "$work/out"; then echo "controls: recorded an excluded case" >&2; exit 1; fi

# The ledger.
printf '## a\n## b\n' >"$work/briefs"
ledger() { awk -v mode=check -v briefs="$work/briefs" -f dev/ledger.awk "$1"; }
printf 'a\tcheap\t-\tpending\tx\ttrue\nb\tcheap\ta\tpending\ty\ttrue\n' >"$work/units"
accepts "a sound ledger" ledger "$work/units"
sed "s/^a${tab}cheap${tab}-/a${tab}cheap${tab}b/" "$work/units" >"$work/bad"
rejects "a dependency cycle" ledger "$work/bad"
sed "s/${tab}a${tab}pending/${tab}a${tab}landed/" "$work/units" >"$work/bad"
rejects "a unit landed before what it needs" ledger "$work/bad"
sed 's/^b/c/' "$work/units" >"$work/bad"
rejects "a unit without a brief" ledger "$work/bad"
starts() { awk -v mode=field -v field=blocked -v unit=b -v claims=a -v briefs="$work/briefs" -f dev/ledger.awk "$1" >"$work/reason"; ! grep -q . "$work/reason"; }
printf 'a\tcheap\t-\tpending\tsrc/x/\ttrue\nb\tcheap\t-\tpending\tsrc/\ttrue\n' >"$work/units"
rejects "a claim on files another unit is writing" starts "$work/units"
sed "s,\(src/[x/]*\),+\1," "$work/units" >"$work/shared"
accepts "two claims on shared files" starts "$work/shared"

# Packs.
printf 'pack-a\t^known\n' >"$work/packs"
printf 'donor/known\tm\taa\tdynamic\t\ndonor/new\tm\taa\tdynamic\t\n' >"$work/cases"
rejects "a counted case that no unit owns" awk -f dev/packs.awk "$work/packs" "$work/cases"
rejects "a pack that is not a unit" awk -v units="$work/units" -f dev/packs.awk "$work/packs" "$work/cases"

# Purity.
purity() { xsh dev/purity.xsh -- "$work/tree"; }
plant() { rm -rf "$work/tree"; mkdir -p "$work/tree/src/layout"; printf '%s\n' "$1" >"$work/tree/src/layout/planted.xsh"; }
plant 'pure f() -> Int { 1 }'
accepts "pure code" purity
plant 'let out = run.text ld --version'
rejects "a subprocess" purity
plant 'let info = elf.inspect(p"a.o")?'
rejects "foreign ELF inspection" purity
plant 'use tests.reloc.vectors'
rejects "an import from outside src" purity
plant 'proc f() { let _ = p"a".read_bytes()? }'
rejects "an effect outside src/io" purity
plant '# run ld here
let text = "run ld"'
accepts "the word in a comment or string" purity

# Relocation vectors: one altered expectation must be noticed.
mkdir -p "$work/checkout"
cp -R src tests dev xsht-config.ini conformance "$work/checkout/"
awk 'BEGIN { FS = OFS = "\t" } $1 == "R_X86_64_64" && !done { $7 = "ff" substr($7, 3); done = 1 } { print }' conformance/vectors/x86_64.tsv >"$work/checkout/conformance/vectors/x86_64.tsv"
wrong_vector() { (cd "$work/checkout" && xsh dev/vectors.xsh -- x86_64 2>&1 | grep -q '1 wrong'); }
accepts "the altered vector being reported" wrong_vector
echo "controls: rejected: a wrong relocation value"

sh dev/lab.sh sh dev/lab/verify-controls.sh
