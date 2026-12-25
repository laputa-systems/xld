#!/bin/sh
# Claims a ready unit: creates origin/hill/UNIT, which fails if another worker has it, and a worktree for it.
set -eu

UNIT=${1:?usage: claim.sh UNIT}
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
common=$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)
WT=$(dirname -- "$common")/.work/wt/$UNIT
cd "$ROOT"
git fetch -q --prune origin
reason=$(REVISION=origin/main sh dev/ledger.sh field "$UNIT" blocked)
[ -z "$reason" ] || { echo "claim: $UNIT cannot start: $reason" >&2; exit 1; }
[ ! -e "$WT" ] || { echo "claim: $WT already exists" >&2; exit 1; }
git push -q --force-with-lease="refs/heads/hill/$UNIT:" origin "origin/main:refs/heads/hill/$UNIT" || { echo "claim: another worker has just claimed $UNIT" >&2; exit 1; }
git worktree add -q -b "hill/$UNIT" "$WT" origin/main || { echo "claim: $UNIT is claimed but its worktree failed; fix the cause, then: git worktree add -B hill/$UNIT $WT origin/hill/$UNIT" >&2; exit 1; }
sh "$WT/dev/setup.sh"
echo "claim: work in $WT; start with: make brief UNIT=$UNIT"
