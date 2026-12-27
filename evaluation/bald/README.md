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

## Qualification run (x86_64, threadripper lab image, `qualify.xsh`)

`evaluation/bald/qualify.xsh` runs explicit arms (repeated tools become separate A/A arms),
a thread budget and executable output verification. x86_64, 7 alternating rounds, arms
`mold1=mold, bald1=bald, mold2=mold, bald2=bald, xld1=xld`, `--thread-count 4` for mold and
`BALD_THREADS=4` for bald-elf (xld has no thread knob; it is the serial interpreter build),
all with `BALD_CACHE=0`, `XSH_PREPARED_CACHE=off`, fresh outputs; host load 12-19 (shared
threadripper; the A/A arms differ by up to 1.8x, so treat medians as noisy):

| arm | exit | wall ms per round | median | user ms median | output |
| --- | --- | --- | ---: | ---: | --- |
| `mold1` | 0 | 371, 56, 67, 36, 31, 155, 265 | 67 | 0 | verify ok, behavior ok, `b6a8f8d8…` |
| `mold2` | 0 | 128, 399, 46, 123, 52, 113, 165 | 123 | 0 | verify ok, behavior ok, `b6a8f8d8…` |
| `bald1` | 0 | 19, 19, 19, 19, 17, 30, 42 | 19 | 1 | verify ok, behavior ok, `a79f111e…` |
| `bald2` | 0 | 22, 95, 23, 20, 18, 34, 32 | 23 | 0 | verify ok, behavior ok, `a79f111e…` |
| `xld1` | 0 | 38370, 41804, 36950, 35070, 34080, 33099, 43252 | 36950 | 36665 | verify ok, behavior ok, `e710c9c1…` |

All five arms exit 0, verify structurally (`dev/lab/verify.xsh`) and run (`runtime-fixture`)
correctly. On this 4-thread, shared-host run Bald is ~3-5x faster than mold (median 19-23 ms
against 67-123 ms; the A/A spread shows the noise band) and ~1,600-1,900x faster than the
serial xld. The 12.1x mold/bald figure from the earlier 3-round default-thread run had mold
running through the musl loader in a glibc container.

A second 7-round run of the same arms at the `68e80f1e6` pin started at load 9 and saw the
load rise to 32 during the run (threadripper shared): all arms exit 0 and verify, Bald median
30-32 ms (min 22-23), mold 207-223 ms (min 100-167), xld 54.3 s (min 41.8 s) — a
contaminated repeat that agrees on the ordering (Bald several times faster than mold) but not
on the factor; the AMD64 window is still not clean.

### ARM64 (aarch64 runtime fixture, ctrs arm64 VM, `qualify.xsh`)

9 alternating rounds, arms `mold1=mold, bald1=bald, bald2=bald, mold2=mold`, `--thread-count 4` /
`BALD_THREADS=4`, aarch64 binary from the official v1.1.0 musl release (70,922,920 B,
sha256 `62ff4fb7…`; the pinned aarch64 build was not made — the pinned x86_64 build
`021e02c5df` is glibc-dynamic because the musl target lacks `renameat2`; a pinned aarch64 musl
build attempted natively on Alpine 3.25 aarch64 with rust 1.100.1 and clang 20 failed at link
with the same `undefined reference to renameat2`, so the pinned commit cannot link for musl on
either architecture). Quiet window on the mac (`start_load` 3.15, `end_load` 3.15):

| arm | exit | wall ms per round | median | min | user ms median | output |
| --- | --- | --- | ---: | ---: | ---: | --- |
| `mold1` | 0 | 40, 31, 26, 24, 24, 24, 35, 32, 30 | 30 | 24 | 1 | verify ok, behavior ok, `d13d3ccd…` 6,827,608 B |
| `mold2` | 0 | 40, 28, 26, 25, 29, 29, 24, 25, 27 | 27 | 24 | 0 | verify ok, behavior ok, `d13d3ccd…` 6,827,608 B |
| `bald1` | 0 | 60, 59, 57, 54, 55, 49, 51, 58, 69 | 57 | 49 | 0 | verify ok, behavior ok, `bfc6de9b…` 6,967,496 B |
| `bald2` | 0 | 82, 57, 52, 54, 53, 51, 61, 59, 60 | 57 | 51 | 0 | verify ok, behavior ok, `bfc6de9b…` 6,967,496 B |

On this fixture on aarch64 **mold is about twice as fast as Bald** (median 27-30 ms against
57 ms; the A/A arms agree within ~10%), opposite of the AMD64 result where Bald is several
times faster than mold. The aarch64 binary is the official v1.1.0 musl release, dynamically
linked against its musl loader. xld was not re-run in this window; its arm64 fixture baseline
at the `68e80f1e6` pin is in `conformance/perf.tsv` (25.9 s).

An earlier aarch64 run of the same arms under host load 49-172 qualified structure and behavior
only (all arms exit 0, verify/behavior ok, outputs identical) and its wall times were
unusable.

Pending: an AMD64 re-run in an exclusive window (the recorded x86_64 run saw load 12-19: mold
67-123 ms against Bald 19-23 ms) and the published scorecard reproduction.
