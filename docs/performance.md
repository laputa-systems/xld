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
| `emit` | `image.image` and the endbr rewrite; for `-r`, `relocatable.combine`; for `--separate-debug-file`, the split |
| `stamp` | `digest.stamp` (or the split's equivalent) |
| `publish` | `files.publish`/`publish_pair` and report files in `link_here` |

`emit` includes relocation application and section serialization because relocation happens inside
`image.image`; the phase names match the instrumented LAB-10 boundaries except that `relocate` is
not a separate mark yet.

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
the median paired wall, CPU and peak RSS; the xld output size, SHA-256 and execution allocation
counters (`xsht runtime-stats --json`); the per-phase wall milliseconds and CPU ticks of round 1
against the baseline; and the verify, compare and behavior checks. The ratchet fails when xld's
output grows or changes at the same size, when mold's output changes, when execution allocation
bytes/count/peak grow, when an output check fails, or when total phase CPU ticks grow by more than
20% plus 20 ticks.

Phase lines go to a file (`XLD_TIMING=<file>`) and never to stdout, so the TSV stays parseable. On
a contended host wall and RSS move with the load; the recorded load per round shows how comparable
a run was.

## Substrate adoption

Generic XSH improvements measured by the LAB-9/LAB-10 lane (shared/frozen list evaluation,
dense typed arrays, zero-copy byte views, positioned mutable buffers, allocation-free scalar reads)
are adopted by bumping the XSH pin in `tools.toml` and re-running the paired baselines. XLD does
not add linker-specific helpers or native intrinsics.
