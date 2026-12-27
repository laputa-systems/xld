# Bald evaluation lane

Bald (`github.com/kevinheavey/bald`) is a pinned research reference, an independent
test source and an aspirational performance competitor for xld. It is not a donor:
mold stays the primary donor and practical regression oracle, and Bald never decides
disputed semantics (authority hierarchy in [`docs/qualification.md`](../../docs/qualification.md)).

Pins live in [`pins.tsv`](pins.tsv). The benchmarked revision for reproduction is
`021e02c5dfd30f9225bf32293f0b38f5630bf27a`; `4c835e44cc49d71d48ae08064ddbcfd425df535b`
is for implementation research only. Record the pin with every number taken from it.

## What the lane does

1. **Reproduce the scorecard numbers.** Run the same workload objects, flags and
   thread count through mold, Bald and xld in paired, order-balanced rounds and
   compare the mold-relative ratio with Bald's reported figure. Bald reports ELF
   1.56x-1.60x mold and a fixed four-thread scorecard of Bald 1.38x mold, Wild
   0.98x (Rust driver 1.70x, Zed debug 1.85x, Bevy dylib 1.78x, mold itself 1.19x,
   C++ LTO 1.15x, ThinLTO 0.96x; losses on single-threaded archives and ThinLTO).
   Borrow Bald's methodology with the numbers: A/A controls, balanced seeded arm
   order, cold full link with `BALD_CACHE=0` and unique outputs, executing every
   output, confidence intervals and Holm-adjusted comparisons.
2. **Evaluate its differential material.** Its ELF differential corpus and its
   independent output validators are candidate inputs to xld's test layers. A
   discrepancy found by Bald is an independent finding, never an oracle verdict;
   a xld disagreement is minimised and decided by the authority hierarchy.

The lane runs outside the correctness gates: it never edits `conformance/cases.tsv`
or `conformance/passing.tsv`.

## First slice

`sh dev/bald-repro.sh measure` runs the xld runtime fixture (`dev/runtime-fixture`,
x86_64 objects, `-static -e _start --gc-sections -z norelro`) through mold,
bald-elf and xld in paired alternating rounds inside the lab, with the pinned
bald-elf binary at `.work/tmp/bald-elf` (built from pin `021e02c5df`, recorded in
the TSV header), and writes a TSV with wall time, RSS, output bytes and SHA-256
per round. `sh dev/bald-repro.sh pins` validates the pin table.

## Open items

- Build or obtain `bald-elf` at the pin on both hosts; only `x86_64` is started.
- Run the full Bald-vs-Wild-vs-mold scorecard workloads (`scripts/bench-scorecard.py`
  in Bald) where the reference environment exists; record which workloads were not
  reproduced here.
- Port the ELF differential corpus selection and the independent validators into
  an xld-side checker that never weakens the donor matrix.

## Measured so far (2026-12-27)

x86_64 runtime fixture (`dev/runtime-fixture/inputs.x86_64.tsv`, 1,217 objects, 35,138,392 B),
threadripper, single link per round, 3 alternating rounds, verify/behavior/compare ok for all
three linkers (`evaluation/bald/repro.xsh`; outputs: mold 6,418,552 B, Bald 6,397,160 B,
xld 6,393,936 B):

| run | host context / load | mold | bald-elf | xld | mold / bald |
| --- | --- | --- | --- | --- | --- |
| pinned `021e02c5df` (built in `rust:1.100-bookworm`, 456,807,632 B, sha256 `cbb7a75b…`, version string `bald LLD 23.1.1 compatible (bald-1.0.0)`) | bookworm container, load 19.7-22 | 315 / 363 / 161 ms (median 315) | 40 / 26 / 25 ms (median 26) | 56.8 / 48.3 / 52.9 s (median 52.9) | 12.1x |
| official v1.1.0 musl release binary (not the pin; 73,968,768 B) | x86_64 lab image, load 10-17 | 162 / 445 / 207 ms (median 207) | 25 / 403 / 24 ms (median 25) | 38.4 / 38.8 / 46.9 s | 8.3x |

The pinned run used the lab's musl `mold` 3.1.0 through `/lib/ld-musl-x86_64.so.1` with the lab's
`libgcc_s.so.1` (glibc container), so its mold/Bald ratio carries different startup costs than a
native-musl run; its RSS column is a harness artifact (all rows equal) and is not used. The pinned
binary is glibc-dynamic and the fixture objects/sysroot are musl-static, which is fine for linking
but means the pinned numbers are not directly comparable to the lab-image run. Bald's reported
scorecard is 1.38x mold (four threads) on its own workload matrix; this lane measures the xld
runtime fixture, not that matrix, so no claim of reproduction or refutation of the scorecard is
made yet. Next: run the pinned binary as a musl build (add a static-linking patch or a musl
toolchain build) and then Bald's own scorecard workloads where inputs exist.
