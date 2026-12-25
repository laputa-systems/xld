#!/bin/sh
# Fails when a unit's branch changes a file outside its paths, adds a personal path, or has a malformed commit subject.
# Everything is read from revisions. Ownership comes from BASE, so a branch cannot widen its own scope.
set -eu

UNIT=${1:?usage: scope.sh UNIT [BASE [HEAD]]}
BASE=${2:-origin/main}
HEAD=${3:-HEAD}
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .work/tmp
work=$(mktemp -d .work/tmp/scope.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
owns=$(REVISION=$BASE sh dev/ledger.sh field "$UNIT" owns)
git diff --no-renames --name-only "$BASE...$HEAD" >"$work/paths"
[ -s "$work/paths" ] || { echo "scope: $UNIT changes nothing" >&2; exit 1; }
awk -v unit="$UNIT" -v owns="$owns" '
    BEGIN { n = split(owns, path, ",") }
    { ok = 0; for (i = 1; i <= n; i++) if (index($0, path[i]) == 1) ok = 1; if (!ok) { print "scope: " unit " may not change " $0; bad = 1 } }
    END { exit bad }' "$work/paths" >&2
git log -p --format='%B' "$BASE..$HEAD" >"$work/log"
awk '!/^-/ && /(\/Users\/|\/home\/)[a-z]/ { print "scope: a personal path would become public: " $0; bad = 1 } END { exit bad }' "$work/log" >&2
git log --no-merges --format='%s' "$BASE..$HEAD" >"$work/subjects"
awk '!/^(feat|fix|perf|refactor|docs|test|build|chore|revert)(\([a-z0-9-]+\))?!?: [^A-Z].*[^.]$/ || length($0) > 72 { print "scope: want type(scope): lowercase subject, at most 72 characters, no final period: " $0; bad = 1 } END { exit bad }' "$work/subjects" >&2
echo "scope: $UNIT stays inside its files"
