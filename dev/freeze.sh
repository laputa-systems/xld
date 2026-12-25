#!/bin/sh
# Coordinator only: re-decides which cases count on this host. Changing the judge is reviewed apart from changing the linker.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
rm -rf .work/freeze
mkdir -p .work/freeze
for run in donor donor-again reject hollow; do
    linker=${run%-again}
    set -- xsh dev/lab/suite.xsh -- "$linker" ".work/freeze/$run.tsv" --jobs "${XLD_JOBS:-0}"
    [ "$run" != donor ] || set -- "$@" --log-argv
    echo "freeze: $run"
    sh dev/lab.sh "$@"
done
sh dev/lab.sh xsh dev/lab/freeze.xsh -- .work/freeze
sh dev/lab.sh sh dev/lab/tools.sh write
awk -F '\t' '!/^#/ { n[$2 " " $4]++ } END { for (k in n) print "freeze: " k " " n[k] }' conformance/cases.tsv | sort
