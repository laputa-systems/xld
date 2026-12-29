# Buildlib integration experiment (non-production)

The owner steering of 2026-12-29 moved the frontier beyond the runtime fixture: link real
fleet products with xld as the candidate and mold 3.1.0 as the production linker and
comparison oracle. The plan and its non-production gating are in
[`docs/roadmap.md`](../../docs/roadmap.md) ("Buildlib integration experiment"). This file
holds the receipts.

The fixture ratchet in `conformance/perf.tsv` stays the gated regression signal; the receipts
here are not gates. Production linking stays on mold: xld is an explicit per-task linker on
a disposable clone (compiler-driver adapter, no global symlink), and mold/lld rescue stays
explicit and recorded.

## Method

For each workload both linkers get identical inputs and the same ordered argv:

- **oracle** — mold 3.1.0 builds the product the way the repository's own build would.
- **candidate** — xld (the pinned `release-7455894643` toolchain; `/opt/xsh/xsh
  src/main.xsh -- <argv>` in the lab image) builds from the same argv, through an
  admitted-argument adapter when the compiler driver's link line uses wrapper forms.

Recorded per workload:

- link wall / user / system time and peak RSS, in alternating paired rounds (medians);
- inputs: object/archive count, total input bytes, output size;
- compatibility: output size and SHA-256, ELF semantic comparison (`compare.xsh`),
  refused argv and diagnostics, and run-time behavior of the linked product;
- scaling where the workload admits it: object-count growth and the linker's worker budget,
  plus the synthetic large-archive and high-relocation sweeps.

## Workloads

Order follows the roadmap: (1) complete XSH runtime link, (2) Crabc-linked static PIE
binaries, (3) representative fleet binaries — xgit first, then xsht and stuff.

Results are added below as each workload is measured.
