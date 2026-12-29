#!/bin/sh
# Runs every admitted case with the hybrid-compiled xld linker (the native-program built from the
# unchanged src/main.xsh with `native-lex package --hybrid`) and ratchets the run against the recorded
# interpreter passes, the same way dev/score.sh does for the interpreter. Results stay in
# .work/score-hybrid.tsv and the case logs in .work/score-hybrid.tsv.d. Runs outside the correctness
# gates: this is the native-execution conformance lane.
#
# Environment:
#   XLD_NATIVE_BIN  host path to the hybrid native-program binary (required)
#   XLD_JOBS        parallelism passed to the suite runner (default: all cores)
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
NATIVE=${XLD_NATIVE_BIN:?XLD_NATIVE_BIN is required}
OUT=${XLD_HYBRID_OUT:-.work/score-hybrid.tsv}
[ -x "$NATIVE" ] || { echo "hybrid-score: not executable: $NATIVE" >&2; exit 2; }
mkdir -p .work/tmp/hybrid
cp "$NATIVE" .work/tmp/hybrid/xld-native
chmod 755 .work/tmp/hybrid/xld-native
# The container writes the result dir as root; a previous run's dir may not be removable from the
# host, so use a fresh output path (XLD_HYBRID_OUT) for each run.
rm -f "$OUT" 2>/dev/null || true
sh dev/lab.sh sh -c "sh dev/lab/tools.sh check && exec xsh dev/lab/suite.xsh -- hybrid $OUT --jobs \"\$1\"" sh "${XLD_JOBS:-0}"
awk -v mode=report -f dev/score.awk conformance/cases.tsv conformance/passing.tsv "$OUT"
awk -v mode=ratchet -f dev/score.awk conformance/cases.tsv conformance/passing.tsv "$OUT"
