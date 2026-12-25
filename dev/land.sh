#!/bin/sh
# Coordinator only, after reading each diff: merges the named units into main if every check passes on the merged tree.
# Usage: land.sh UNIT...   One failure lands none of them.
set -eu

[ "$#" -gt 0 ] || { echo "usage: land.sh UNIT..." >&2; exit 2; }
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)
PRIMARY=$(dirname -- "$common")
WT=$PRIMARY/.work/wt/land
cd "$ROOT"
git fetch -q --prune origin
BASE=$(git rev-parse origin/main)
[ "$(git rev-parse HEAD)" = "$BASE" ] || { echo "land: run this from a checkout of origin/main, so that main's judge is the one that runs" >&2; exit 1; }
git diff --quiet HEAD -- dev conformance tests || { echo "land: the judge has uncommitted changes" >&2; exit 1; }
for unit in "$@"; do
    git rev-parse -q --verify "origin/hill/$unit" >/dev/null || { echo "land: no branch hill/$unit on origin" >&2; exit 1; }
    sh dev/scope.sh "$unit" "$BASE" "origin/hill/$unit"
done
git worktree add -q --detach "$WT" "$BASE" || { echo "land: another land is running, or one was killed; then: git worktree remove --force $WT" >&2; exit 1; }
trap 'cd "$PRIMARY"; git worktree remove --force "$WT"' EXIT
trap 'exit 1' HUP INT TERM
cd "$WT"
for unit in "$@"; do
    git merge -q --no-ff -m "chore($unit): merge hill/$unit" "origin/hill/$unit" || { echo "land: hill/$unit conflicts with main or an earlier unit; merge main into it first" >&2; exit 1; }
done
make -s check
make -s ratchet
for unit in "$@"; do RESULTS=.work/score.tsv make -s command UNIT="$unit"; done
make -s record
for unit in "$@"; do
    awk -v unit="$unit" 'BEGIN { FS = OFS = "\t" } $1 == unit { $4 = "landed" } { print }' conformance/units.tsv >.work/units.tsv
    mv .work/units.tsv conformance/units.tsv
done
sh dev/ledger.sh check
git add conformance/units.tsv conformance/passing.tsv
git commit -q -m "chore(conformance): record landed units" -m "Landed: $*. Their checks, the native tests, the purity audit and the score ratchet passed on the merged tree."
git push -q origin "HEAD:refs/heads/main"
for unit in "$@"; do git push -q origin --delete "hill/$unit"; done
echo "land: $* on main at $(git rev-parse --short HEAD)"
