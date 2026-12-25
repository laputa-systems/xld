#!/bin/sh
# Runs every case with xld and scores it. The results stay in .work/score.tsv and the logs in .work/score.tsv.d.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
sh dev/lab.sh sh -c 'sh dev/lab/tools.sh check && exec xsh dev/lab/suite.xsh -- xld .work/score.tsv --jobs "$1"' sh "${XLD_JOBS:-0}"
awk -v mode=report -f dev/score.awk conformance/cases.tsv conformance/passing.tsv .work/score.tsv
