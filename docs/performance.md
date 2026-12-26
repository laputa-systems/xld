# Performance hillclimb

The admitted correctness matrix passes natively on aarch64 and x86_64. Performance is the next
frontier: the fleet-scale runtime fixture links an independently compiled XSH runtime closure, and
xld is slower and heavier than mold by roughly an order of magnitude (see
[`runtime-fixture.md`](runtime-fixture.md)). This document defines the phase instrumentation and
the measurement protocol the hillclimb uses. It adds no optimizer-specific build modes: no PGO, no
linker-specific native intrinsics, and production defaults stay unchanged.

## Phase timings: `XLD_TIMING`

When the environment variable `XLD_TIMING` is set to a file path, each link truncates that file and
writes one line per phase boundary:

```
PHASE	<name>	<monotonic_ns>	<cpu_ticks>	<rss_kb>	<hwm_kb>
```

- `monotonic_ns` is XSH's process monotonic clock (`time.monotonic()`, nanoseconds since the
  interpreter's origin). The delta between consecutive marks is a phase's wall time.
- `cpu_ticks` is user plus system CPU ticks of the xsh process from `/proc/self/stat`
  (`utime + stime`, 100 ticks per second on Linux). The delta is a phase's CPU time.
- `rss_kb` and `hwm_kb` are `VmRSS` and `VmHWM` from `/proc/self/status` (peak so far). CPU ticks
  and memory are zero on hosts without `/proc/self`.

A relative path is resolved against the directory the command line started in, before `-C`
changes directory. Writing is best effort: an unset variable, an unwritable path or an unreadable
`/proc` never fails a link, and link output bytes are unchanged whether timing is on or off.
Each mark reads three small files and rewrites the timing file; for wall-time comparisons treat
timing as measurement overhead and pair runs.

### Marks and their boundaries

| Mark | Written after |
| --- | --- |
| `enter` | the link starts, before any input is read |
| `load` | `inputs.load_all` and `version_files.read` |
| `select` | `selection.select_with_roots`, symbol normalization and `machine_for` |
| `prepass` | COMDAT dedup, defsym override, provides, segment shaping, warning checks, strip and gdb-index input scan; for `-r`, before `relocatable.combine` |
| `gc` | `gc.collect` (or its start when `--gc-sections` is off) |
| `icf` | `icf.fold` (or before the merge when `--icf` is off) |
| `merge` | `merge.merge`, `ehframe.construct`, `property.construct`, legacy init/fini conversion, section validation and boundary overrides |
| `resolve` | the first `symbols.resolve`, needed-library selection, dynamic import scan, undefined/type checks, TLS relaxation and `versioning.apply` |
| `dynamic` | GOT slot assignment, dynamic CIE imports, `assemble.linker_object` and the second `symbols.resolve` |
| `resolve2` | `tlscheck.validate`, before undefined-policy resolution |
| `layout` | `arrange.arrange` and the PLT flags |
| `relocate` | `image.relocate`: every chunk's piece bytes (late contents, NOBITS zeroes or `apply.relocated`), and the `--emit-relocs` preparation; for `-r`, `relocatable.combine` starts here |
| `pack` | `image.pack_image`: chunk bytes with compression, inter-piece gaps, chunk offsets and program headers as runs at their file offsets |
| `emit` | `image.serialize`: symbol table, section header table, file header and the final bytes, then the endbr rewrite; for `-r`, `relocatable.combine` ends here; for `--separate-debug-file`, the split reports `emit` after its main and debug images |
| `stamp` | `digest.stamp` (or the split's equivalent) |
| `publish` | `files.publish`/`publish_pair` and report files in `link_here` |

The phase names match the instrumented LAB-10 boundaries. Records in `conformance/perf.tsv` and the
phase table below were taken before `emit` split into `relocate`, `pack` and `emit`; their `emit`
covers all three marks and their `select` and `merge` are unchanged. The next recorded baseline
lists the split marks.

Not covered: XSH parses, checks and prepares xld before `enter`, so the `enter` line's `monotonic_ns`
and `cpu_ticks` are the preparation cost, and its `hwm_kb` includes the interpreter's own peak.

## Paired measurement protocol

The runtime fixture (`dev/runtime-fixture`) supplies the workload on native aarch64 and x86_64
(`TARGET=x86_64`). A measurement batch:

1. Verifies the object manifest digests and copies the inputs to container-local storage.
2. Runs mold and xld alternately (order flips each round), at least three rounds, recording
   `/proc/loadavg` with each round.
3. For xld, enables `XLD_TIMING` and captures the phase lines; records total wall/user/system time
   and peak RSS from `time.measure`, and execution allocation count, bytes and peak from
   `xsht runtime-stats --json` with `XSH_PREPARED_CACHE` pinned the same way for every run.
4. Checks output bytes and SHA-256 per run and, once per linker, the ELF semantic comparison
   (`compare.xsh`), structural verification (`verify.xsh`) and runtime behavior.

Deterministic quantities gate the ratchet: output SHA-256 and size, execution allocation count and
bytes, and per-phase CPU ticks. Wall time and peak RSS are reported paired against mold and against
the previous baseline on the same host; they only gate on a quiet host because other campaigns
share the machine.

## Running the harness

`dev/runtime-fixture/perf.xsh` runs the paired rounds and the checks inside the lab. `dev/perf.sh`
enters the lab, ensures the fixture objects match the manifest (preparing them when missing), and
compares the run with `conformance/perf.tsv` through `dev/perf-report.xsh`:

```
TARGET=aarch64|x86_64 sh dev/perf.sh              # or: make perf (host's target)
TARGET=aarch64|x86_64 sh dev/perf.sh --record     # or: make perf-record
```

`record` rewrites the target's baseline rows from the candidate run. The report prints, per linker,
the median paired wall, CPU and peak RSS; the maximum host load over the rounds; the xld output
size, SHA-256 and execution allocation counters (`xsht runtime-stats --json`); the per-phase wall
milliseconds and CPU ticks of round 1 against the baseline; and the verify, compare and behavior
checks.

The ratchet fails on: xld output growth or changed bytes at the same size, changed mold output,
an output check failure, execution allocation bytes or count above the baseline by more than 0.5%,
execution allocation peak above the baseline by more than 5% plus 1 MiB, total phase CPU ticks
above 1.5 times the baseline plus 20 ticks, or a single phase's CPU ticks above 3 times its
baseline plus 20 ticks. The allocation counters repeat to within about 0.1% and output identity is
exact; wall time and phase CPU ticks move with host contention by up to about 30% at the same load
average (observed on threadripper: 46.3 s CPU at load 12-17, then 54.5 s at load 10-15 for the
same commit and allocation counters), so those use the wide gross-regression bounds above and are
otherwise reported for comparison.

Phase lines go to a file (`XLD_TIMING=<file>`) and never to stdout, so the TSV stays parseable. On
a contended host wall and RSS move with the load; the recorded load per round shows how comparable
a run was.

## Baselines

`conformance/perf.tsv` holds the recorded baselines, measured at `71e0ce9`. Both are three
alternating rounds with `XLD_TIMING` on for xld, on native hosts:

| | x86_64 mold | x86_64 xld | aarch64 mold | aarch64 xld |
| --- | --- | --- | --- | --- |
| host | threadripper, load 12-17 | same | mac lab, load 2-5 in VM | same |
| wall (median) | 197 ms | 46,864 ms | 2,086 ms | 75,362 ms |
| CPU, user+system (median) | 2 ms | 46,340 ms | 79 ms | 72,473 ms |
| peak RSS (median) | 45.2 MB | 482.2 MB | 37.1 MB | 533.4 MB |
| output bytes | 6,418,552 | 6,393,936 | 6,827,608 | 6,823,728 |
| execution allocations (`runtime-stats`) | — | 113.8 M, 46.82 GB, 400 MB peak | — | 95.2 M, 47.91 GB, 450 MB peak |

Round 1 phase wall ms (CPU ticks in parentheses):

| phase | x86_64 | aarch64 |
| --- | --- | --- |
| load | 102 (8) | 1,100 (112) |
| select | 17,120 (1,707) | 8,057 (802) |
| prepass | 715 (71) | 1,186 (118) |
| gc | 1,619 (160) | 2,595 (254) |
| icf | 13 (0) | 8 (0) |
| merge | 7,180 (715) | 11,550 (1,154) |
| resolve | 880 (89) | 2,030 (201) |
| dynamic | 585 (58) | 1,025 (102) |
| resolve2 | 62 (5) | 268 (22) |
| layout | 1,213 (121) | 2,542 (252) |
| emit | 13,881 (1,385) | 30,240 (3,024) |
| stamp | 25 (2) | 307 (30) |
| publish | 56 (6) | 1,656 (227) |
| total | 43,451 (4,327) | 62,564 (6,298) |

`select` and `emit` dominate on both processors (`emit` 48% on aarch64, `select` 39% on x86_64);
`merge` is 16-18%. The rest of the wall time is XSH preparation before `enter`. On x86_64 the
phase total is 43.5 s of the 46.9 s wall and the `runtime-stats` execution figures are 46.8 GB in
113.8 M allocations. Both outputs are smaller than mold's (24,616 B on x86_64, 3,880 B on aarch64)
and pass `verify.xsh`, `compare.xsh` and the runtime behavior check. The aarch64 samples moved
between 73.3 s and 81.2 s wall across rounds, so wall and RSS are context, not ratchet gates.

## Substrate adoption

Generic XSH improvements measured by the LAB-9/LAB-10 lane (shared/frozen list evaluation,
dense typed arrays, zero-copy byte views, positioned mutable buffers, allocation-free scalar reads)
are adopted by bumping the XSH pin in `tools.toml` and re-running the paired baselines. XLD does
not add linker-specific helpers or native intrinsics.
