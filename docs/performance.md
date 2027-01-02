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

The phase names match the instrumented LAB-10 boundaries; `emit` is split into `relocate`,
`pack` and `emit` as the lab lane asked, and the records in `conformance/perf.tsv` list the split
marks.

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

`conformance/perf.tsv` holds the recorded baselines. The table below is the original baseline,
measured at `ceb66f6` after the `emit` split; the file was re-recorded at `a2a4fe9` with the
`release-cbfcff179` pin (see "Landed adoption" below for the current numbers). Both are three
alternating rounds with `XLD_TIMING` on for xld, on native hosts:

| | x86_64 mold | x86_64 xld | aarch64 mold | aarch64 xld |
| --- | --- | --- | --- | --- |
| host | threadripper, load 4.5-9.6 | same | mac lab, load 1.6-3.7 in VM | same |
| wall (median) | 155 ms | 46,421 ms | 158 ms | 43,698 ms |
| CPU, user+system (median) | 3 ms | 46,236 ms | 2 ms | 42,390 ms |
| peak RSS (median) | 41.2 MB | 485.3 MB | 37.1 MB | 539.8 MB |
| output bytes | 6,418,552 | 6,393,936 | 6,827,608 | 6,823,728 |
| execution allocations (`runtime-stats`) | — | 113.8 M, 46.82 GB, 402 MB peak | — | 95.2 M, 47.91 GB, 452 MB peak |

Round 1 phase wall ms (CPU ticks in parentheses):

| phase | x86_64 | aarch64 |
| --- | --- | --- |
| load | 83 (8) | 104 (10) |
| select | 19,545 (1,951) | 8,176 (814) |
| prepass | 730 (71) | 961 (95) |
| gc | 1,629 (162) | 2,415 (238) |
| icf | 13 (0) | 6 (1) |
| merge | 7,378 (736) | 9,751 (974) |
| resolve | 1,053 (105) | 1,077 (106) |
| dynamic | 639 (62) | 632 (63) |
| resolve2 | 62 (5) | 98 (8) |
| layout | 1,160 (116) | 1,648 (164) |
| relocate | 12,806 (1,278) | 20,595 (2,058) |
| pack | 34 (3) | 77 (7) |
| emit | 278 (27) | 961 (94) |
| stamp | 13 (0) | 9 (0) |
| publish | 46 (5) | 89 (6) |
| total | 45,469 (4,529) | 46,599 (4,638) |

The split shows where the old `emit` mark's time went: relocation application is 44% of the phase
total on aarch64 and 28% on x86_64, while packing costs 34-77 ms and serializing the tables and
headers 278-961 ms. `select` is 43% on x86_64 and 18% on aarch64; `merge` is 16-21%; `gc` and
`layout` are under 6%. The rest of the wall time is XSH preparation before `enter`. Both outputs
are smaller than mold's (24,616 B on x86_64, 3,880 B on aarch64) and pass `verify.xsh`,
`compare.xsh` and the runtime behavior check. Wall and RSS move with host load across rounds; the
phase CPU ticks are the comparison figure.

## Substrate adoption

Generic XSH improvements measured by the LAB-9/LAB-10 lane (shared/frozen list evaluation,
dense typed arrays, zero-copy byte views, positioned mutable buffers, allocation-free scalar reads)
are adopted by bumping the XSH pin in `tools.toml` and re-running the paired baselines. XLD does
not add linker-specific helpers or native intrinsics.

### Locally qualified XSH pair (experiment pin)

The substrate improvements land on XSH `master` before a release is published; the principal
authorized measuring against a locally built pair meanwhile. These pairs are built with the
release `dist` profile (fat LTO, one codegen unit, `XSH_CODEGEN=llvm`, `XSH_LIBC=musl`,
`XSH_SOURCE_REVISION=<sha>`) in the pinned XSH test image
(`oci.17166969.xyz/xsh/test@sha256:b95d844cc19c1534c80a0ee1908537fca29b9f972cf1dce8d36491669491d80f`),
not with the release workflow, and are used only for measurement; `tools.toml` stays on the
published release until one carries the same commits.

| pair | XSH commit | target | xsh bytes / sha256 | xsht bytes / sha256 |
| --- | --- | --- | --- | --- |
| substrate | `2be6974b152c4e740357e041c03595c04cd6865d` | x86_64-linux-musl | 30,898,392 / `706ebe57105873914fb7e09ce015c62865a7f81517ab16fc86eb9117364e092b` | 44,372,824 / `3a1e6a61df0bb76143577ad5ef001ed1c7e9a85160e7a10cfb792017b7806c4c` |
| substrate | `2be6974b152c4e740357e041c03595c04cd6865d` | aarch64-apple-darwin | 23,666,000 / `77dba48c63cf5eea4e3ebb1923a2fbfc02e87b8b0554c27a81965b18ef079cef` | 34,980,512 / `1996e8087690e04666fa9ae7217f40a12c041afb0000db453f30c0281b943ea2` |
| substrate | `2be6974b152c4e740357e041c03595c04cd6865d` | aarch64-linux-musl | 23,996,208 / `fdb517a3fa3ae85fde6e8b287bbe597e47254ed75657955fcf55ee360d4a9182` | 35,438,256 / `18bd9393ba7e88f563392a3d0f5a469de42afe2b56ccfd8a9f31cdaf97465912` |
| substrate + P1 | `96ab6516f87a40bd270b0a628098ff9135f590c6` | x86_64-linux-musl | 30,926,040 / `21007780d9c39d77fc4c0968ca7abbc2143437f1eb02da278ef5c392772438d5` | 44,398,808 / `f50f6831cb51486b05ce65975f51017ce858e0caa739cd53533844f2a4b5e8c9` |
| substrate + P1 + #1696 | `cbfcff1791a41ceecc43db100081303af6355549` | x86_64-linux-musl | 30,926,808 / `96555d3fd62cfc00fb117af53744e760f6995f4115a429054178d88506a00d7b` | 44,400,344 / `5b1d0b70034531b895ad6e295a8f7380f0ffc75ccda264b45acacc87d3b454de` |
| substrate + P1 + #1696 | `cbfcff1791a41ceecc43db100081303af6355549` | aarch64-linux-musl | 24,019,632 / `010aa8eff5ec7980cfbca67fa6cb859bf9f8dcfbe193bf649ae02939a2f9cd95` | 35,462,448 / `10cd9b3d89c45e3d3a0f98e50dc49e0bd3efe12625b57bbf7dc32bc2c9d12948` |
| base | `be6de06694f173768f54a60d178e327a070ff3aa` | x86_64-linux-musl | 33,144,024 / `40702c61193c5f2b44620d859fd1b62a4f0cb06448412c28a916f75248832878` | 48,441,560 / `9b6d75c630710b87dd2fca6c99c9570f775410b017420f5d6436623e02ba007c` |

`2be6974b1` contains #1669 shared lists, #1686 byte-native Path accessors, #1688 iteration
borrowing, #1689 `bytes.read_le`/`read_be`, #1690 inline method args and #1691 in-place
copy-on-write `bytes.with_le`/`with_bytes`; `96ab6516f` adds #1693 dense scalar lists;
`cbfcff179` adds #1696, which makes an optional-fallback `??` match inline in a
Result-returning proc so `bytes.read_le(data, w, at) ?? 0` no longer copies the receiver.
The dist build's final native-receipt step reads `.git` inside the container and fails in
a worktree (its `.git` is a file pointing outside the container); the binaries are produced
before it and report the commit with `xsh --version`.

Measured on threadripper with the runtime fixture, paired alternating rounds, container-local
objects and `XSH_PREPARED_CACHE=off`, xld `f64114f` unmodified (runtime-only):

| metric | pinned `be6de066` (load ~9-11) | same-recipe base `be6de066` (load ~6-9) | local pair `2be6974b1` (load ~4.5) |
| --- | --- | --- | --- |
| wall (median) | 57.8 s | 57.2 s | 44.4-45.7 s |
| CPU | 57.6 s | 56.9 s | 44.2-45.5 s |
| execution allocations | 46.82 GB / 113.9 M | 46.82 GB / 113.9 M | 19.49 GB / 80.1 M |
| `relocate` | 16.8 s | 15.8 s | 10.3 s |
| `select` | 22.7 s | 20.4 s | 19.4 s |
| `merge` | 9.7 s | 8.2 s | 8.4 s |

Loaded comparisons: the pinned release and the same-recipe base agree on allocation totals, so the
distribution libc is not the cause; against the pinned release at equal load (~9-11) the local
pair cut execution bytes 58.4% and count 29.7%, wall 8.4% and CPU 9.4%, with output SHA-256
unchanged. The recorded `ceb66f6` baseline (46.4 s) was taken at load 4.5-9.6 and sits between.

Adding #1693 dense scalar lists (`96ab6516f`, xld unmodified, measured at load 18-27 on
threadripper) changed the deterministic counters only slightly: execution bytes 19.49 -> 19.65 GB
(+0.8%), count 80.1 -> 80.4 M (+0.4%), peak 402.2 -> 398.8 MB (-0.85%), output SHA-256
unchanged. That matches the lab lane's isolated P1 measurement on aarch64 (bytes +0.02%, count
-0.15%, peak -0.78%): xld's only dense-eligible tables are its two 47,308-cell `List[List[Int?]]`
layout tables, while the peak is dominated by per-symbol and per-relocation records.

XLD-side API adoption was measured separately and is not landed yet: replacing `bytes.unpack_le`
with `bytes.read_le` in the ELF field readers raised execution bytes from 19.49 GB to 20.79 GB
(+6.7%) because `bytes.read_le(data, …)` copies the receiver `Bytes` per call inside a
Result-returning proc in `2be6974b1` (kernel: 13.9 MB vs 0.99 MB over 5,000 calls), and the
in-place `bytes.with_bytes` form saves only ~0.4% in `relocated`. The copy is reported upstream;
adoption lands once XSH fixes the read and the full native matrix confirms identical outputs.

On aarch64 the mac lab ran the runtime fixture in three paired rounds of the local
aarch64-linux-musl pair (`2be6974b1`, xld `f64114f` unmodified, container-local `objects-aarch64`
of 1,309 objects, `XSH_PREPARED_CACHE=off`, host load 1.2-1.5) against the recorded `ceb66f6`
baseline: output bytes and SHA-256 unchanged (`6,823,728` / `f6adabb3...`), execution allocations
dropped from 47.91 GB to 14.98 GB (-68.7%) and from 95.2 M to 72.6 M (-23.7%), execution peak
stayed 452.4 MB (baseline 452.3 MB), and `relocate` fell from 20.6 s to 12.5-14.8 s per round
while `select` (7.0-9.1 s) and `merge` (9.6-11.5 s) moved with host load. The platform difference
from x86_64 (-68.7% vs -58.4% execution bytes) is in the allocator accounting of the old pin,
not in the link.

## Columnar symbol and relocation tables (experiment)

The record representation of `object.Symbol` and `object.Relocation` is the largest single
consumer of retained parse memory. The `perf-columnar` experiment (branch `hill/perf-columnar`,
commit `7938099`; not landed) stores each numeric field in a dense scalar column of its own and
keeps text in side lists, with typed accessors that materialize contract records only on demand:

- `SymbolColumns` (in `src/contracts/object.xsh`): `names`, `labels` and `suffixes` side lists; dense
  `values`, `sizes`, `flags` (bind, kind, visibility, variant_pcs and place tag packed in one
  Int), `sections` and `subsections` (place numeric payloads, -1 unused) and `discarded`
  (`discarded_from`, -1 null).
- `RelocationColumns`: dense `offsets`, `kinds`, `symbols`, `addends`, a `sources` index column (-1
  none) and four dense `source_*` columns for the replacements `--emit-relocs` keeps.
- `symbol_at`, `relocation_at`, `symbols_of`, `relocations_of`, `columns_of_symbols`,
  `columns_of_relocations`, `update_symbols`, `update_relocations`, `slice_symbols` and
  `concat_symbols` preserve `object.Place` and optional
  `SourceRelocation` semantics; `tests/elf/columns_test.xsh` round-trips every `Place` variant.

Reduced kernel `dev/perf-columnar.xsh` on threadripper with the P1 pair (`96ab6516f`, dist
build, `xsht runtime-stats --json`, one run per cell, host load 6-12). Per-entry cost is flat
across N (1,024 to 1,048,576), so both forms are linear; the constants differ:

| kernel (per entry, N=1,048,576) | records | columns | ratio |
| --- | --- | --- | --- |
| symbols: allocated bytes | 1,562 B | 457 B | 0.29x |
| symbols: allocation count | 20.3 | 8.05 | 0.40x |
| symbols: retained peak | 649 B | 368 B | 0.57x |
| symbols: build time | 6.7 us | 4.1 us | 0.61x |
| relocations: allocated bytes | 498 B | 201 B | 0.40x |
| relocations: allocation count | 5.03 | 0.001 | ~0 |
| relocations: retained peak | 273 B | 169 B | 0.62x |
| relocations: build time | 2,591 ns | 625 ns | 0.24x |

The symbol build includes one `f"_sym{index}"` name per entry in both forms, so the record
column shows only the record, enum box and list-growth traffic; for relocations the dense
columns grow in place and add no allocation per element. Reading costs are dominated by
interpreter constant factors, not by column storage: `table.field[index]` inside a loop (the
record field lookup repeats every iteration) ran 10x slower than binding `let offsets =
table.offsets` before the loop (50.1 ms vs 4.6 ms at 65,536 relocations). With local bindings
relocation iteration was 70 ns/entry against 90 ns/entry for record iteration, and symbol
iteration 826 ns/entry against 520 ns/entry; `symbol_at` materialization is ~2.5-10 us/entry.

Fixture probe `dev/perf-columnar-fixture.xsh` over the 1,217 x86_64 fixture objects through the
real parser (P1 pair, `xsht runtime-stats`, x86_64 fixture of 50,713 symbols and 276,305
relocations; every mode checksums 53,146,087,204):

| probe mode | execution bytes | allocation count | retained peak | wall |
| --- | --- | --- | --- | --- |
| records (`object.parse`, 3,763 ms) | 979.6 MB | 7.62 M | 177.6 MB | 3.76 s |
| parse then convert per object | 1,266.1 MB | 8.68 M | 102.7 MB | 3.80 s |
| direct columnar parse, all columns pushed (`7938099` era) | 1,006.3 MB | 6.85 M | 119.1 MB | 3.32 s |
| direct columnar parse, sparse columns (`2225b7d`) | 977.8 MB | 6.69 M | 108.3 MB | 3.94 s |

The direct columnar parse prototype (`src/elf/columns_reader.xsh` at the time; now folded into
`src/elf/object.xsh`, with `object.Object` carrying `SymbolColumns` and `RelocationColumns`
end to end) mirrors `object.parse` with the same validation and materializes identical records; side columns that
hold only their default (labels, suffixes, subsections, discarded, relocation sources) are null
and absent. Against the record parser it keeps execution bytes flat (-0.2%), cuts allocation
count 12.2% and the retained parse peak 39.0% (-69.2 MB). Its wall is +4.7% on this probe.

Two costs bound the columnar build on XSH `96ab6516f`, both measured with the P1 pair:

- A push loop fills a dense `List[Int]` column at 62 B and 0.002 allocations per entry of growth
  traffic (`a += [i]`, 276,305 entries: 4.8 MB peak for a 0.6 MB column); `List[Str]` costs 78 B
  and one allocation per entry. Four relocation record pushes cost 261 B/entry (2 allocations);
  four dense Int columns cost 275 B/entry (0.001 allocations). The retained memory falls because
  the columns are 8 B per numeric field, but the growth traffic during the build stays close to
  the record's.
- A comprehension over `bytes.unpack_le(...) ?? 0` costs 224 B and 3 allocations per element on
  `96ab6516f`, against 71 B and 1 allocation for the same read in a push loop, and 15 B for a
  comprehension over a plain expression. Four such comprehensions cost 927 B/entry, so a
  comprehension-built parser measured 1,288.8 MB (+31.6%) on the fixture probe while a
  push-loop parser measured 1,006.3 MB. XSH PR #1696 (optional fallback match inlined in
  Result-returning procs) targets this path and must be re-measured before the parser is built
  with comprehensions.

The columnar representation is now the linker's `object.Object` contract for symbols and
relocations; sections and groups remain records, and the accessors keep materialization to
cold paths. Hot loops bind the columns to locals before iterating, avoiding `table.field[index]`
inside the loop (the table record's field lookup repeats per iteration; binding the column to
a local first is ~10x faster in a loop).

### `read_le`/`read_be` adoption after #1696

With XSH #1696 merged, the same adoption patches were re-measured against the
`cbfcff179` pair on threadripper (x86_64 fixture, two rounds per variant, load 3.3-4.7,
`XSH_PREPARED_CACHE=off`, xld `d833c04` plus the patch):

| variant | execution bytes | execution count | execution peak | output SHA-256 |
| --- | --- | --- | --- | --- |
| xld unmodified | 19.651 GB | 80.42 M | 398.76 MB | `e710c9c1…` |
| `read_le`/`read_be` only | 19.384 GB (-1.36%) | 75.36 M (-6.30%) | 398.76 MB | `e710c9c1…` |
| `read_le` + in-place `with_bytes` | 19.297 GB (-1.80%) | 75.10 M (-6.65%) | 398.76 MB | `e710c9c1…` |

The receiver copy is gone: the field readers alone now save 267.6 MB and 5.06 M allocations on
the fixture, and the in-place relocation buffer saves 86.8 MB and 0.26 M more. Wall medians
(38.4 / 39.2 / 38.7 s) stay inside host-load noise. The patches are not landed while
`tools.toml` still pins the published release, which lacks #1696; they land with the pin bump
once a release carries `cbfcff179`. The columnar fixture probe on the `cbfcff179` pair
reproduces the P1-pair counters exactly (records 979.6 MB / 7.615 M / 177.56 MB; direct
columnar parse 977.8 MB / 6.690 M / 108.35 MB; same checksum 53,146,087,204) at 2.98 s and
3.25 s wall.

### Per-call frame allocations in the relocation loop

With the `cbfcff179` pair an `xsht profile` of the x86_64 fixture link showed the largest
remaining execution allocation was per-call frames: pure helpers that match on
`request.Machine` (or an enum payload) allocate about 1.9-2.9 kB per call, so the relocation
loop paid them on every one of its 219,088 entries (`field_width`, `might_relax`,
`relaxable_sequence`, `rewrites_here` each twice via `sequence.rewrites`, plus `got.reference`,
`encoded` and `tombstone.is_dead`). Micro-repro on the same pair: `pure f(x: Int) -> Bool { x ==
1 or x == 2 }` costs 0.1 B/call, `if x == 1 { return true }; x == 2` 184 B, `match machine` on a
two-variant enum about 2,000 B, and a `match` over a payload enum with a list index 312 B. The
XSH captain is widening the scalar plan to admit these bodies; independently, `relocated()` was
restructured in XLD (branch `hill/perf-substrate-adopt`, commit `e83ea06`) to cache field widths
and operand classes per relocation kind across a section and to inline the per-kind got and TLS
predicates with one hoisted machine test.

Measured on the fixture with the `cbfcff179` pair, xld `5d94f49` unmodified against the adoption
branch (`3773d8e` read_le + in-place `with_bytes`; `e83ea06` adds the relocation-loop caches):

| host | variant | execution bytes | allocation count | peak | relocate (round 1 / 2) | output SHA-256 |
| --- | --- | --- | --- | --- | --- | --- |
| x86_64 | unmodified | 19.651 GB | 80.42 M | 398.76 MB | 9.07 / 8.72 s (904 / 870 ticks) | `e710c9c1…` |
| x86_64 | `3773d8e` | 19.297 GB (-1.80%) | 75.10 M (-6.65%) | 398.76 MB | 9.19 / 8.87 s (916 / 885 ticks) | `e710c9c1…` |
| x86_64 | `e83ea06` | 15.618 GB (-20.5%) | 64.43 M (-19.9%) | 398.75 MB | 6.04 / 6.47 s (599 / 645 ticks) | `e710c9c1…` |
| aarch64 | unmodified | 14.987 GB | 72.53 M | 448.85 MB | 12.51 / 13.41 s (1250 / 1337 ticks) | `f6adabb3…` |
| aarch64 | `e83ea06` | 11.610 GB (-22.5%) | 58.71 M (-19.0%) | 448.84 MB | 7.93 / 9.57 s (793 / 956 ticks) | `f6adabb3…` |

Output bytes and SHA-256 are identical in every row (x86_64 6,393,936 B; aarch64 6,823,728 B).
Wall medians on x86_64 were 38.4 s unmodified and 36.1 s at `e83ea06` (loads 2.7-4.2, so wall
is noisy; the phase CPU ticks are the comparison figure); on aarch64 the two rounds ran 41.7 and
41.4 s unmodified against 33.7 and 37.5 s at `e83ea06` (load 0.92-0.96). The relocation loop's
remaining per-kind helpers (`encoded`, `amd64.encode`, `tombstone.is_dead`) are still per-call
frame allocations and stay as follow-ups while XSH's scalar plan work lands. The adoption branch
stays unlanded until the `tools.toml` pin bumps to a release containing `cbfcff179`.

### Inflate, merge and comdat inlining (`hill/perf-substrate-adopt` at `64387ea`)

The adopt2 profile above also ranked the inflation of libc.a's compressed debug sections
(`inflate.zlib` 12.5 s inclusive, 5.08 GB allocated, 2,099 sections), `merge.rewrite` (1.28 s
exclusive, 809 MB) and a handful of per-relocation helpers. Four changes followed on the
branch, each measured on the x86_64 fixture with the `cbfcff179` pair:

- `inflate.xsh` (`2c20101`): `take` becomes one if-expression and `decode` accumulates its
  result without an early return and with the table columns bound before the loop; a 200k
  kernel on the 1696 pair drops `take` from 2,521 to 1 B/call and `decode` from 146 to 8 B/call.
- `merge.xsh` (`6f7b6cc`): per-object `Map[Int, Split]`, Int-keyed group symbol map, a
  precomputed list of which section symbols are split, and unchanged relocation records reused
  instead of copied.
- `comdat.xsh` (`e40961a`): the dropped-section relocation redirect is a precomputed per-symbol
  list applied in a comprehension instead of a per-relocation helper.
- `apply.xsh` (`64387ea`): the dead debug target check is inlined into `relocated()`.

A `select.xsh` rewrite that replaced the string-keyed `parsed` and `selected` maps with index
lists was reverted: list element stores copy the list, and the change cost about 2.5 s of
selection time (1,620 -> 1,369 checkered CPU ticks once reverted).

x86_64 fixture, xld `6c9b4a0` unmodified against the branch (two rounds each, `cbfcff179` pair,
`XSH_PREPARED_CACHE=off`, loads 1.95-2.8 in the branch rounds and 3.5-4.2 in the unmodified run):

| variant | execution bytes | allocation count | execution peak | wall (round 1 / 2) | relocate | merge | select | output SHA-256 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| unmodified | 19.651 GB | 80.42 M | 398.76 MB | 39.2 / 37.7 s | 9.07 / 8.72 s (904 / 870 ticks) | 7.99 / 7.32 s | 15.17 / 14.88 s | `e710c9c1…` |
| `e83ea06` (reloc caches) | 15.618 GB | 64.43 M | 398.75 MB | 35.0 / 37.1 s | 6.04 / 6.47 s | 7.09 / 7.91 s | 15.00 / 15.41 s | `e710c9c1…` |
| `64387ea` (all above) | 10.810 GB (-45.0%) | 53.83 M (-33.1%) | 342.06 MB (-14.2%) | 32.6 / 32.7 s | 5.69 / 5.64 s (567 / 561 ticks) | 6.54 / 6.70 s | 13.73 / 13.85 s | `e710c9c1…` |

Every variant keeps output bytes (6,393,936) and SHA-256 identical. The `64387ea` branch also
passes the full 940-test unit suite with the locally built read_le-aware darwin pair. It stays
unlanded until `tools.toml` pins a release containing `cbfcff179`; the XSH captain is also
widening the scalar plan to admit `match`-returning and early-return bodies, which would remove
the same per-call frame cost inside the remaining helpers (`amd64.encode`, `arrange.address_of`,
`arrange.admitted`).

On aarch64 with the `cbfcff179` arm64-linux pair in the mac lab (xld `6c9b4a0` unmodified vs
`64387ea`, two rounds, `XSH_PREPARED_CACHE=off`): execution bytes 14.987 -> 10.430 GB (-30.4%),
allocation count 72.53 -> 51.78 M (-28.6%), execution peak 448.85 -> 384.65 MB (-14.3%), output
SHA-256 `f6adabb3…` and 6,823,728 bytes unchanged. Unmodified rounds were 41.7 and 41.4 s wall;
the branch rounds were 58.9 s (a contended round whose every phase CPU count doubled) and 36.6 s
(relocate 12.51 / 13.41 -> 8.82 s, merge 10.42 / 9.60 -> 9.04 s, select 7.78 / 8.28 -> 8.27 s).

### Decode tables and PC bias (`hill/perf-substrate-adopt` at `d27afc0`)

The next profile of `64387ea` ranked `inflate.build` (two sites, 820 MB exclusive: it filled a
`List[Int]` by index, and each write copies the list) and `merge.pc_bias` (67,848 calls, 129 MB,
a frame per call). `build()` now concatenates one comprehension per code length (nonzero-length
symbols in canonical order, which is the same table `decode` reads), and `rewrite()` computes the
PC bias inline with the machine test hoisted out of the relocation loop; `pc_bias` is gone. A
2,000-build micro on the `cbfcff179` pair drops `build` from 482 KB to 30 KB per table (16x) and
from 809 to 599 ms.

x86_64 fixture, `cbfcff179` pair, two rounds:

| variant | execution bytes | allocation count | execution peak | wall (load) |
| --- | --- | --- | --- | --- |
| `64387ea` | 10.810 GB | 53.83 M | 342.06 MB | 32.6 / 32.7 s (load 2.3-2.8) |
| `d27afc0` | 10.027 GB (-7.2%) | 49.53 M (-8.0%) | 342.06 MB | 36.1 / 34.5 s (load 4.2-3.9) |

Output bytes (6,393,936) and SHA-256 `e710c9c1…` are identical; the wall rounds differ in host
load and are not comparable. Cumulative against the pinned release baseline: execution bytes
46.82 -> 10.03 GB (-78.6%), allocation count 113.9 -> 49.5 M (-56.5%).

### PC bias cache (`hill/perf-substrate-adopt` at `8fa6292`)

Inlining the PC bias as an `or`-chain in `rewrite()` measured worse than the helper it replaced
(`rewrite` exclusive went 511 -> 671 MB), so `pc_bias()` is restored and looked up once per
relocation kind in a per-call map. x86_64 fixture, `cbfcff179` pair, two rounds:

| variant | execution bytes | allocation count | execution peak | merge (round 1 / 2) | wall (load) |
| --- | --- | --- | --- | --- | --- |
| `d27afc0` | 10.027 GB | 49.53 M | 342.06 MB | 7.26 / 7.12 s | 36.1 / 34.5 s (load 4.2-3.9) |
| `8fa6292` | 9.869 GB (-1.6%) | 48.87 M (-1.3%) | 342.06 MB | 6.72 / 6.56 s | 34.3 / 32.7 s (load 3.0-2.9) |

Output bytes and SHA-256 `e710c9c1…` are identical. Cumulative against the pinned release
baseline: execution bytes 46.82 -> 9.87 GB (-78.9%), allocation count 113.9 -> 48.87 M (-57.1%).

A further attempt keyed the merge hash table's slots by a `Map[Int, Int]` instead of a dense
`List[Int]` to avoid the list-tail copies in `fill_table`. Measured against `8fa6292` on the
x86_64 fixture it was worse: execution bytes 9.869 -> 10.011 GB (+1.4%) and count 48.87 ->
50.45 M (+3.2%) with the same output, because map inserts copy as well; the change was
reverted and is not on the branch.

### Wrapping word arithmetic helpers (`hill/perf-substrate-adopt` at `188ec28`)

The profile showed `xxh3.of` at 5.8 s inclusive on the x86_64 fixture (22,282 calls), with
`words.sub` and `words.mul_fold` each allocating a frame per use: `sub` called `add` twice and
`mul_fold` built a `Wide` record through `mul_wide`. `sub` now expands the nested wrapping add
inline and `mul_fold` computes the folded product with no record. A 60k-call micro on the
`cbfcff179` pair drops `xxh3.of` from 7,842 to 5,490 B and 65 to 33 allocations per short name
and from 12,722 to 8,018 B and 121 to 57 per medium name; the reference vectors are unchanged.
On the fixture (two rounds, loads 5.5-7.2) execution bytes fell from 9.869 to 9.835 GB (-0.34%)
and allocation count from 48.87 to 48.37 M (-1.0%), with identical output; wall time was not
comparable at the higher load. Cumulative against the pinned baseline: 46.82 -> 9.84 GB
(-79.0%) and 113.9 -> 48.37 M (-57.5%).

## Columnar object end-to-end (`hill/perf-columnar` at `6982a7f`)

The prototype became a complete contract change on the branch: `object.Object.symbols` and
`.relocations` are `SymbolColumns` and `RelocationColumns` in `src/contracts/object.xsh`
(dense `values`, `sizes`, `flags`, `offsets`, `kinds`, `symbols`, `addends`, sparse nullable
side columns for labels/suffixes/subsections/discarded/sources; per-field accessors,
`symbol_at`/`relocation_at`, `columns_of_*`, `symbols_of`/`relocations_of`, `slice_symbols`,
`concat_*`, `update_*`), the ELF reader builds columns directly, all 47 consumer files were
swept and the hot loops (`apply.relocated`, `select`, `gc`, `merge`, `arrange`, `symbols`,
`icf`, `comdat`, `emit`, `dynamicout`, `link`) read columns directly. `xsht check` is clean
(231 files), 948 tests pass (was 946), purity passes, and the x86_64 fixture link output is
byte-identical (SHA-256 `e710c9c1…`, 6,393,936 B; verify/behavior/compare ok).

Two rounds of the x86_64 fixture link on the `cbfcff179` pair, xld `21aebd8` unmodified against
the branch:

| variant | execution bytes | allocation count | execution peak | max RSS | relocate (round 1) |
| --- | --- | --- | --- | --- | --- |
| unmodified | 19.651 GB | 80.42 M | 398.76 MB | 486.5 MB | 9.07 s |
| columnar `6982a7f` | 21.289 GB (+8.3%) | 84.70 M (+5.3%) | 278.11 MB (-30.3%) | 459.9 MB | 12.53 s |

The memory win is as designed, but bytes, count and relocation time regressed because the
accessor helpers themselves hit the evaluator cost reported to the XSH lane: `xsht profile` of
the branch attributes 1.05 GB to `object.place_of` (356,379 calls, 2,947 B/call), 744 MB + 513 MB
to `symbol_place` (2-3.7 KB/call) and 568 MB to `unresolved_weak` (now calling
`symbol_undefined`/`symbol_bind`/`symbol_key_at`, 2,592 B/call) — small pure helpers containing
enum matches and branches, each paying the ~2.5-3 KB call frame the XSH enum-path work targets.
Per the principal's steering the branch is not compensated with inlined accessors; it waits on
the runtime fix and on the release pin before landing.

### Columnar object with the merge-hold-lifted pair (`f23d8dd33`, branch `1143fee`)

XSH master `f23d8dd33` (merged #1697/#1698/#1699/#1701/#1702/#1703/#1705/#1706/#1707) was built
locally as an `x86_64-unknown-linux-musl` pair (`xsh` 31,088,088 B `7bb6c132…`, `xsht` unchanged
`5b1d0b20…`) and measured against the x86_64 fixture. On main `ff7820b` unmodified the pair is
neutral: 47.2/47.6 s wall, execution allocations 9,836,286,513 B / 48,414,156 count / 342.06 MB
peak, 426.6 MB RSS (baseline 9,835,248,174 B / 48.37 M / 342.06 MB peak) — the #1702/#1703/#1706/
#1707 improvements target shapes this link does not exercise in hot loops.

`hill/perf-columnar` was rebased onto `ff7820b` (`1143fee`; 23 conflict hunks in `object.xsh`,
`merge.xsh`, `apply.xsh`, `comdat.xsh` resolved keeping both intents; `xsht check` clean, 951 tests
pass, purity ok, ladder 01/02/10 pass native and x86_64 emulated) and measured on the same pair:

| variant (`f23d8dd33` pair) | wall (2 rounds) | execution bytes | allocation count | execution peak | max RSS | output SHA |
| --- | --- | --- | --- | --- | --- | --- |
| main `ff7820b` | 47.2 / 47.6 s | 9.836 GB | 48.41 M | 342.06 MB | 414.5 MB | `e710c9c1…` |
| columnar `1143fee` | 50.4 / 47.0 s | 12.091 GB (+22.9%) | 55.10 M (+13.8%) | 246.05 MB (-28.1%) | 446.7 MB (+7.8%) | `e710c9c1…` |

Output bytes and SHA-256 are identical and verify/behavior/compare pass. `xsht profile` of both
links on the same pair attributes the +2.25 GB to columnar's helper shapes still on the frame
route: `place_of` 1.07 GB over 363,965 calls (2,947 B / 8.2 allocations per call; main calls it
24,556 times only), `symbol_place` 0.74 GB over 209,578 calls (3.5 KB/call),
`arrange.symbol_in_file` 0.99 GB vs main's 0.41 GB and `arrange.address_of` 0.87 GB vs main's
0.36 GB (both now call `symbol_place` and match its payload-carrying `Place`), and
`apply.unresolved_weak` 0.57 GB vs main's 0.00 GB (column-accessor calls on the frame route).
`relocate` (`relocated`) is 4.52 GB against main's 2.57 GB.

The follow-up `8659af2` (rebased on `9b7e453`) removed that chain without compensating inlines:
the hot loops dispatch on the place tag column and read section, subsection and label columns
directly; `unresolved_weak` reads the packed flags column; predicate results are bound before
branching. On the same `f23d8dd33` pair (2 paired rounds, load 14-28):

| variant (`f23d8dd33` pair) | wall (2 rounds) | execution bytes | allocation count | execution peak | max RSS | output SHA |
| --- | --- | --- | --- | --- | --- | --- |
| main `ff7820b` | 47.2 / 47.6 s | 9.836 GB | 48.41 M | 342.06 MB | 414.5 MB | `e710c9c1…` |
| columnar `df023b6` | 36.4 / 35.9 s | 9.019 GB (-8.3%) | 44.95 M (-7.1%) | 220.8 MB (-35.5%) | 427.7 MB (+3.2%) | `e710c9c1…` |

Profile: `symbol_place` 1.29 GB over 363,965 calls → 0.01 GB over 5,906; `place_of` 1.07 → 0.01 GB;
`unresolved_weak` 0.57 → 0.00 GB; `address_of` 0.92 → 0.50 GB; `symbol_in_file` 0.99 → 0.61 GB;
`relocated` 4.52 → 2.82 GB. On the pinned `cbfcff179` release pair in the lab image it measures
9.019 GB / 44.98 M / 220.84 MB peak, 41.95 / 44.6 s, same output SHA, verify/behavior/compare ok.
`xsht check` is clean (232 files), 951 tests pass and purity passes. What remains is XSH's
frame route for non-scalar helpers with a call in a match arm (3.10 GB own cost in 88 helpers on
main, independent of columnar) and the pin bump.

## Native execution feasibility (`native-lex`, experiment)

Under the principal's direction the hot-kernel idea was measured with XSH's native/AOT
experiment at master `35e375a97` (feature `native-lex`, off by default; nothing in the product
enables it). Details and reproduction in [`evaluation/native/README.md`](../evaluation/native/README.md).

- Coverage of the whole linker program (`native-lex package src/main.xsh` at xld `c2e1b41`):
  **290 of 1,407 functions** (20.6%). None of the 25 hottest functions compile; the 50 compiled
  hot sites are leaf helpers (`merge.locate` 67,848 calls, `tombstone.value`, `version.names.base`,
  ...). Top refusals: `Bytes` parameter (181), module-qualified call (145), `for` over a record
  (131), calls an uncovered function (114), enum constant tag (93), `Result` patterns (155),
  record spread (77), `ExprBytes` (74), `word_and` method (68), `StmtMatch` (66).
- Whole-linker fixture, same revision (`35e375a97` interpreter vs the `native-program` executable
  with the 290 functions; 2 alternating rounds, load 6-11, output SHA `e710c9c1…` identical):
  interpreter 36.3 / 35.8 s wall (35.95 / 35.51 s user); native 37.1 / 35.4 s (35.40 / 35.14 s
  user) — no measurable change, because the covered functions carry almost none of the time.
- Covered scalar kernel (`evaluation/native/kernel_harness.xsh`: binary search over a 256-entry
  `List[Int]` called 1,000,000 times; `compiled: 2 of 3 functions`): interpreted median 4,846 ms
  (4,840 / 4,846 / 4,952) vs native median 114 ms (114 / 114 / 109) — **42.5x faster**, output
  `127497688` identical, including the native executable's full image verification at start.
- Conclusion: the substrate's native route already gives large gains on covered scalar kernels;
  the binding constraint is translator coverage (`Bytes` parameters, module-qualified calls,
  `for` records, enum payloads, `Result` patterns). Native execution is worth pursuing upstream
  for xld's kernels, not a source-level rewrite of xld.

## Landed adoption (pin `release-cbfcff179`, `a2a4fe9`)

XSH published `release-cbfcff1791a41ceecc43db100081303af6355549` (2026-12-26T19:56Z, with the
macOS assets attached at 20:09Z). It carries #1669 shared lists, #1686 byte-native Path
accessors, #1688 iteration borrowing, #1689 `bytes.read_le`/`read_be`, #1690 inline method
args, #1691 in-place copy-on-write byte writes, #1693 dense scalar lists and #1696 optional
fallback inlining; #1697 and later (#1702 counted for-index loops, #1703 enum values on the
immediate driver) are not in it.

- `ce0b27c` bumped `tools.toml` to the release (darwin xsh 23,699,056 B `0db586ff…`, xsht
  35,013,552 B `d730f4b1…`; aarch64-linux xsh 24,464,584 B `72f84367…`, xsht 35,801,160 B
  `933030a9…`; x86_64-linux xsh 31,081,704 B `4f5bb00b…`, xsht 44,352,872 B `f58a78d4…`).
- `370da96` refroze `conformance/lab/x86_64.sha256` and `aarch64.sha256` from the rebuilt lab
  images; only the xsh/xsht lines changed.
- `e26c5bc` merged `hill/perf-substrate-adopt` (9 commits: `read_le`/`with_bytes` readers,
  relocation-loop per-kind caches, inflate bit reads and decode-table build, merge rewrite,
  comdat and tombstone inlining, PC-bias cache, xxh3 word-helper inlining). `a2a4fe9` recorded
  the unit as landed after `make check`, the aarch64 native matrix (dynamic 395/395, ladder
  36/36 native, ladder x86_64 emulated 36/36, static 46/46, no recorded pass lost) and the
  unit's own check (3 tests).

Paired fixture runs at `a2a4fe9` on the release pin (`sh dev/perf.sh`, three alternating
rounds, `make perf-record` baseline re-recorded from the same runs):

| | x86_64 old | x86_64 new | aarch64 old | aarch64 new |
| --- | --- | --- | --- | --- |
| wall (median) | 46,421 ms | 31,613 ms (-31.9%) | 43,698 ms | 34,345 ms (-21.4%) |
| CPU user+system | 46,236 ms | 31,476 ms (-31.9%) | 42,390 ms | 33,290 ms (-21.5%) |
| peak RSS | 485.3 MB | 420.8 MB (-13.3%) | 539.8 MB | 464.5 MB (-14.0%) |
| execution allocations | 113.8 M, 46.82 GB, 402 MB peak | 48.37 M, 9.835 GB, 342 MB peak | 95.2 M, 47.91 GB, 452 MB peak | 51.22 M, 10.392 GB, 385 MB peak |
| phase CPU ticks (round 1) | 4,529 | 3,045 (-32.8%) | 4,638 | 3,731 (-19.5%) |
| select | 19,545 ms | 14,414 ms | 8,176 ms | 7,046 ms |
| merge | 7,378 ms | 6,160 ms | 9,751 ms | 14,669 ms (load 22) |
| relocate | 12,806 ms | 4,957 ms | 20,595 ms | 9,686 ms |

Output bytes and SHA-256 are identical to the previous baseline in every cell. The x86_64 run
saw load 2; the aarch64 run saw load 22 in the VM, so its phase wall times are contended
(`merge` 14,669 ms against 9,751 ms at the old baseline, while the CPU tick total still fell
19.5%); the recorded `conformance/perf.tsv` rows are from these runs. `perf-columnar` was pending at this point; it landed later at `502f100` (the next section).

## Pin `release-68e80f1e6` and the columnar landing

`a3b77c5` pinned `release-68e80f1e6d63f8fc3ea953cc795dd89a654397e9` (18 assets: #1718, #1722,
#1720, #1721 on top of `35e375a97`'s #1703/#1706/#1707, and #1725) and `710f58e` refroze
`conformance/lab/aarch64.sha256` and `x86_64.sha256` from the rebuilt lab images
(`xld-lab:be7f23be3455cadd`; only the xsh/xsht lines changed: aarch64 xsh `9bd49317…`, xsht
`d31b9570…`; x86_64 xsh `89b180a7…`, xsht `e2fc5595…`). #1725 (the pointer-slot cache fix)
clears the bimodal slow mode of `donor/many-output-sections`: solo six of six runs at 31-35 s
against three of six over 150 s on `35e375a97`; the x86_64 native matrix at the pin is
dynamic 433/433, ladder 36/36 native and 36/36 emulated, static 54/54, no recorded pass lost.

Runtime-only effect of the pin bump (xld unmodified, x86_64 fixture, paired alternation on
threadripper, four rounds each, load 5-11): execution allocation bytes 9,836,540,920 →
7,592,147,487 (-22.8%), allocation count 48,425,056 → 33,810,063 (-30.2%), execution peak
342.06 → 340.09 MB (-0.6%), RSS 423.6 → 417.3 MB (-1.5%), wall median 35.3 → 33.1 s (-6.2%);
output SHA `e710c9c1…` identical.

`hill/perf-columnar` (`62c2d90`) landed on main at `502f100` (`9cae555` merges it into `710f58e`)
after the aarch64 native matrix ratchet at the pin (395 of 395 dynamic, 36/36 ladder native,
36/36 emulated, 46/46 static, no recorded pass lost). Measured at the pin with the
refrozen image on threadripper (three alternating rounds, load 5-8):

| variant (pin `68e80f1e6`) | wall (median) | execution bytes | allocation count | execution peak | max RSS | output SHA |
| --- | --- | --- | --- | --- | --- | --- |
| main `710f58e` | 38.3 s (37.1/38.3/38.7) | 7.593 GB | 33.83 M | 340.09 MB | 422.2 MB | `e710c9c1…` |
| columnar `62c2d90` | 35.9 s (36.1/35.9/34.0) | 7.424 GB (-2.22%) | 34.30 M (+1.41%) | 220.11 MB (-35.28%) | 459.0 MB (+8.7%) | `e710c9c1…` |

Output bytes and SHA-256 are identical and verify/behavior/compare pass; phase CPU ticks total
3,387-3,592 against 3,695-3,848 (`select` 1,589-1,657 against 1,740-1,845, `relocate`
3,342-3,545 against 3,654-3,811). The +1.41% allocation count (over the 0.5% ratchet tolerance,
so the baseline is re-recorded with this change) was traced with `xsht profile` to reading
small list fields from the columnar records (`got.collect`, `arrange.address_of`, and the new
`symbol_place_tag` helper); XSH merged the fix as #1731 (record-field lists shared from
construction) and a 4-way set-associative accepted-type cache as #1734, neither in this pin.
The x86_64 matrix of the merged branch at the pin (local merge of `62c2d90` with `710f58e`) is
also 433/433, 36/36 + 36/36 emulated, 54/54 with no recorded pass lost.

On aarch64 (mac lab image, quiet window, max load 4; `conformance/perf.tsv` aarch64 rows are
recorded from this run, replacing the `cbfcff179` rows): wall 34.35 → 25.94 s (-24.5%), CPU
33.29 → 25.56 s (-23.2%), max RSS 464.5 → 456.2 MB (-1.8%), execution bytes 10.392 → 7.676 GB
(-26.1%), allocation count 51.22 → 35.36 M (-31.0%), execution peak 384.65 → 245.76 MB
(-36.1%), phase CPU ticks total 3,731 → 2,858 (-23.3%; `select` 704 → 391, `merge` 1,172 →
730, `relocate` 968 → 1,093), output SHA `f6adabb3…` unchanged, verify/behavior/compare pass.
An earlier run of the same tree under host load 48 showed the same allocation rows but 2.68x
higher CPU ticks and was discarded.

`donor/relocatable-many-sections` and `-sections2` (80,000 sections, `-r`) show a rarer
per-process slow mode at this pin (about one process in four to eight runs takes 50x longer;
gdb samples of slow-mode processes were not caught — captured processes were in ordinary
evaluation frames). XSH traced the class to direct-mapped collisions in the accepted-type cache
among a dozen-plus live large containers and is replacing it with the 4-way table (#1734).

## Pin `release-12ec751eb` (#1731, #1734, #1735, #1736)

`0306413` pinned `release-12ec751eb459b63b7dc98f3336f4f07507a530ba` (18 assets; xsh/xsht
sha256: x86_64-linux `b45f096f…`/`611766be…`, aarch64-linux `bdf6f05f…`/`bb43e7e6…`,
aarch64-apple-darwin `e8b9e337…` and the matching xsht). #1731 shares record-field lists from
construction; #1734 replaces the accepted-container cache with a 4-way set-associative table;
#1735 and #1736 ride along. `2c51112` refroze the lab locks for image
`xld-lab:933e2970f881ea6a`. The aarch64 image was assembled by installing the release's
verified `xsh`/`xsht` into the previous lab image (the ctrs engine restart at 16:09Z dropped
its donor build cache, and the full rebuild on the loaded mac exceeded 40 minutes); its
`/opt/xsh` digests match `tools.toml` and `dev/lab/tools.sh check` passes. The release predates
the native-translator tranches (#1739 onward), so the translator at this pin is unchanged from
`35e375a97` and `evaluation/native/coverage.tsv` still applies.

Matrices at the pin are clean on both architectures: x86_64 (threadripper) dynamic 433/433,
ladder 36/36 native and 36/36 emulated, static 54/54, no recorded pass lost; aarch64 (mac lab
image) dynamic 395/395, ladder 36/36 + 36/36 emulated, static 46/46, no recorded pass lost.
`donor/relocatable-many-sections` and `-sections2` ran solo four times each (`XLD_CASE_SECONDS=120`):
every pair passed in 79-80 s, so the rare per-process slow mode that #1734 targeted did not
recur in eight cases.

Runtime-only effect of the pin bump against the pinned columnar main at `68e80f1e6`
(deterministic rows from `conformance/perf.tsv`, re-recorded at this pin):

| pin `12ec751eb` vs `68e80f1e6` | x86_64 | aarch64 |
| --- | --- | --- |
| execution allocation bytes | 7,196,453,767 (was 7,423,965,142, -3.06%) | 7,604,129,902 (was 7,675,764,661, -0.93%) |
| allocation count | 33,968,205 (was 34,303,137, -0.98%) | 35,359,706 (was 35,356,166, +0.01%) |
| execution peak | 226,638,142 (was 220,113,238, +2.96%) | 251,037,902 (was 245,755,022, +2.15%) |
| max RSS | 450.5 MB (was 454.2 MB) | 448.7 MB (was 456.2 MB) |
| output SHA-256 | `e710c9c1…` unchanged | `f6adabb3…` unchanged |

Wall and CPU ticks in this record are not comparable with the quiet-window baselines (x86_64
wall 45.7 s against 35.9 s, ticks 4,614 against 3,473; aarch64 36.4 s against 25.9 s, ticks
3,717 against 2,858): both hosts were loaded (threadripper ~35, mac ~35-60; VM load 2) during
the runs. A paired 3-round old/new alternation on threadripper (old image `be7f23be3455cadd`,
new `933e2970f881ea6a`, loads 19-39) put old at wall 49.2/53.0/70.8 s and user 47.0/52.4/69.4 s
against new wall 49.5/64.3/66.7 s and user 51.9/64.3/65.9 s — the signs flip with load and
there is no consistent difference. `conformance/perf.tsv` is re-recorded with these runs so the
ratchet gates against the current measurement; re-record both architectures in a quiet window
when the hosts clear.

The aarch64 quiet-window re-record landed at `9eadfc7` (main `334a970`, pin `release-12ec751eb`,
image `xld-lab:933e2970f881ea6a`, 3 rounds, in-VM max load 0.57, host load1 4.5-5.6): xld wall
16,348 / 16,513 / 16,467 ms (median 16.47 s; the loaded record was 36.36 s), user 16,135 /
16,310 / 16,242 ms, mold 104-118 ms, phase CPU ticks 1,635 (was 3,717; select 258, merge 449,
relocate 447), phase wall total 15,417 ms, execution bytes 7,604,246,965, count 35,364,585,
peak 251,037,822 B, max RSS 455.8 MB, output SHA `f6adabb3…` unchanged, verify/behavior/compare
ok, ratchet no regression. The earlier `68e80f1e6` aarch64 quiet-window row was 25.94 s and
2,858 ticks; the drop to 16.47 s and 1,635 ticks is the `12ec751eb` pin bump plus the quieter
window.

The x86_64 quiet-window re-record landed at main `c1b7402` (pin `release-12ec751eb`, 3 rounds,
threadripper load 8.8-9.2): xld wall 39,816 / 39,040 / 38,343 ms (median 39.04 s; the loaded
record was 45.66 s), user 39,048 / 38,235 / 37,581 ms, mold 400 ms, phase CPU ticks 3,788 (was
4,614; select 1,696, merge 801, relocate 635), phase wall total 38,337 ms, execution bytes
7,196,614,255, count 33,974,892, peak 226,638,062 B, max RSS 426.6 MB (stats 452.5 MB), output
SHA `e710c9c1…` unchanged, verify/behavior/compare ok, ratchet no regression. The earlier quiet
row at `68e80f1e6` was 35.9 s / 3,473 ticks; the load 17-21 pin record was 45.7 s / 4,614 ticks.

## Pin `release-34d13701b` (#1773 error patterns, #1772 crypto, #1771 Ed25519, #1777, #1778)

`66ee15b` pinned `release-34d13701b43f9850420efc98e68b0f87bec74565` (18 assets; Test and Lint
green): #1773 error patterns (`ErrorTest`, `ResultTest`, error payload field reads), #1772
X25519 and ChaCha20-Poly1305 module functions, #1777 regenerated Lean raw-IR exports, #1771
Ed25519 signing, #1778 the `#[cfg(feature = "native-lex")]` gate that lets the dist build
deny-warnings pass. xsh/xsht sha256: aarch64-apple-darwin `6148778b…`/`296f4d24…`,
aarch64-linux-musl `38eb927f…`/`308e895e…`, x86_64-linux-musl `97807843…`/`2ef6ee8f…`.
`b392fad` refroze the lab locks for image `xld-lab:4f48bd4583b1b632`: x86_64 from a full lab
rebuild on threadripper; the arm64 image was assembled by installing the release's verified
aarch64-linux binaries into the previous lab image (the full ctrs build on the shared mac
exceeds the time budget); `/opt/xsh` digests match `tools.toml` and `dev/lab/tools.sh check`
passes. The release's first packaging run failed the Darwin target test on the flaky
`test_cat_broken_pipe_nonzero_and_message`; the rerun passed and the Darwin assets attached.

Matrices at the pin are clean on both architectures: x86_64 dynamic 433/433, ladder 36/36
native and 36/36 emulated, static 54/54, no recorded pass lost; aarch64 dynamic 395/395,
ladder 36/36 and 36/36 emulated, static 46/46, no recorded pass lost. The translator at this
pin is the one measured at `3cc534701` (1,117 of 1,459 functions compiled, 74.42%
profile-weighted; `evaluation/native/README.md`).

Runtime-only deltas against the previous pin `release-12ec751eb` (main `aa05f3d` rows):

| pin `34d13701b` vs `12ec751eb` | aarch64 (quiet window, max load 2) | x86_64 (quiet window, max load 8) |
| --- | --- | --- |
| wall | 15,856 ms (was 16,467, -3.7%) | 38,823 ms (was 39,040, -0.6%) |
| user + system | 15,713 ms (was 16,362, -4.0%) | 36,388 ms (was 38,459, -5.4%) |
| phase CPU ticks | 1,482 (was 1,541, -3.8%) | 3,503 (was 3,788, -7.5%) |
| execution allocation bytes | 7,604,555,022 (was 7,604,246,965, +0.004%) | 7,196,338,287 (was 7,196,614,255, -0.004%) |
| allocation count | 35,376,644 (was 35,364,585, +0.03%) | 33,962,618 (was 33,974,892, -0.04%) |
| execution peak | 251,037,782 B | 226,638,222 B |
| max RSS | 423.3 MB (was 455.8 MB) | 422.0 MB (was 426.6 MB) |
| output SHA-256 | `f6adabb3…` unchanged | `e710c9c1…` unchanged |

The aarch64 run was taken in a quiet window (in-VM max load 2, host load1 ~4): phases select
2,471 ms, merge 4,333 ms, relocate 4,286 ms, emit 523 ms, gc 981 ms, layout 755 ms, resolve
753 ms, dynamic 379 ms (total 14,854 ms). The x86_64 rows were first recorded while threadripper
was shared (load 24-28, wall 55.7 s, ticks 5,365 — load-inflated and since replaced) and then
re-recorded in a quiet window (load 5-8, three rounds, medians): phases select 15.2 s, merge
7.9 s, relocate 6.0 s, gc 1.8 s, layout 1.2 s, resolve 1.3 s, dynamic 0.7 s (total 36.8 s),
3,503 CPU ticks, 0.04% fewer allocations at the same peak; the `conformance/perf.tsv` x86_64
rows are this quiet-window run.

## Pin `release-ed6672896` (#1775 StmtLoop, #1776 list concat, #1781 strmatch, #1764)

`b72b206` pinned `release-ed6672896e713b85393110267d030d65f04df7c6` (18 assets; Test and Lint
green): #1774 store through list-element paths, #1775 `StmtLoop`, #1776 list concat / owned-list
operations, #1781 `ExprStrMatch`/`StmtStrMatch`, #1780/#1782/#1783/#1784/#1786 docs/TODO,
#1764 the native-kit relocation proof (merged; it touches only `experiments/native-kit` and
its workflow). xsh/xsht sha256: aarch64-apple-darwin `bbaf0189…`/`a44c7641…`,
aarch64-linux-musl `52aed984…`/`fb85e4f0…`, x86_64-linux-musl `13a78555…`/`8dbf6837…`.
`276130c` refroze the lab locks for image `xld-lab:1c981fba41f37876`: x86_64 from a full lab
rebuild on threadripper; the arm64 image was assembled from the previous lab image plus the
release's verified aarch64-linux binaries (with permissions and entrypoint restored to the
prior image's configuration); `/opt/xsh` digests match `tools.toml` and `dev/lab/tools.sh check`
passes. A first attempt accidentally pinned `release-1c99bf397` (18 assets, but pre-#1775/#1776);
reverted at `f8d02ba` before any image or lock was built.

Matrices at the pin are clean on both architectures: x86_64 dynamic 433/433, ladder 36/36
native and 36/36 emulated, static 54/54, no recorded pass lost; aarch64 dynamic 395/395,
ladder 36/36 and 36/36 emulated, static 46/46, no recorded pass lost. The translator at this
pin compiles 1,220 of 1,459 functions (83.00% profile-weighted, 4.0x wall; `evaluation/native/README.md`).

Runtime-only deltas against the previous pin `release-34d13701b` (main `292bc96` rows):

| pin `ed6672896` vs `34d13701b` | aarch64 (quiet window, in-VM max load 0.77, host ~5-6) | x86_64 (quiet window, max load 6) |
| --- | --- | --- |
| wall | 15,108 ms (was 15,856, -4.7%) | 36,614 ms (was 38,823, -5.7%) |
| user + system | 15,000 ms (was 15,713, -4.5%) | 36,470 ms (was 36,388, +0.2%) |
| phase CPU ticks | 1,436 (was 1,482, -3.1%) | 3,341 (was 3,503, -4.6%) |
| execution allocation bytes | 7,604,173,686 (was 7,604,555,022, -0.005%) | 7,196,326,931 (was 7,196,338,287, -0.0002%) |
| allocation count | 35,360,755 (was 35,376,644, -0.045%) | 33,962,150 (was 33,962,618, -0.001%) |
| execution peak | 251,037,942 B | 226,638,062 B |
| max RSS | 426.4 MB (was 423.3 MB) | 424.3 MB (was 422.0 MB) |
| output SHA-256 | `f6adabb3…` unchanged | `e710c9c1…` unchanged |

The aarch64 rows are the second of two runs (the first at host load 8-12 gave 16.6 s / 1,652
ticks; the re-run at host load ~5-6 gave 15.1 s / 1,436 ticks; phases select 2,372 ms, merge
4,213 ms, relocate 4,192 ms, gc 947 ms, layout 724 ms, resolve 713 ms, dynamic 355 ms, total
14,366 ms; mold 97 ms). The x86_64 rows are likewise the second run (the first at load 6.5-9
with a 15-minute average of 11 gave 40.4 s / 3,769 ticks; the re-run at load 3-6 gave 36.6 s /
3,341 ticks; phases select 14.7 s, merge 7.5 s, relocate 5.4 s, gc 1.8 s, layout 1.2 s, resolve
1.3 s, dynamic 0.7 s, total 33.6 s; mold 235 ms). Both re-runs also ratcheted clean against the
previous baseline before being recorded.

## Pin `release-93c3c8301` (#1792 codegen lane)

`4dd4baa` pinned `release-93c3c8301446b4137618ece5aa8d296d49145a2a` (18 assets; Test and Lint
green): #1792, the first codegen-quality lane (inline hot typed-op runtime helpers — R/V
accessors, checked arithmetic, word ops, poll chain, enter/leave_call, dense-list `len`/`at`;
checkpoint/fault spans built only on failure; lazily borrowed while-loop call span; inline
fixed-width `bytes.read_le`/`be`), plus docs/TODO/CI commits (#1784, #1786, #1787). xsh/xsht
sha256: aarch64-apple-darwin `9961e76f…`/`45647864…`, aarch64-linux-musl
`3a500537…`/`b6eb108a…`, x86_64-linux-musl `20d03004…`/`9cecbc1d…`. `57840c3` refroze the lab
locks for image `xld-lab:6c7a4a6bddd3b2da`: x86_64 from a full lab rebuild on threadripper; the
arm64 image assembled from the previous lab image plus the release's verified aarch64-linux
binaries (permissions and entrypoint restored as before); `/opt/xsh` digests match `tools.toml`
and `dev/lab/tools.sh check` passes.

Matrices at the pin are clean on both architectures: x86_64 dynamic 433/433, ladder 36/36
native and 36/36 emulated, static 54/54, no recorded pass lost; aarch64 dynamic 395/395,
ladder 36/36 and 36/36 emulated, static 46/46, no recorded pass lost. The translator at this
pin compiles 1,220 of 1,459 functions (83.00% profile-weighted; the codegen lane changes
generated code quality, not coverage — the six-kernel ratchet and slopes in
`evaluation/native/quality/README.md` record search 102->65 ms, merge 78->59 ms at the ratchet
counts and 1.80x-2.72x at larger counts).

Runtime-only deltas against the previous pin `release-ed6672896` (main `98f34d0` rows):

| pin `93c3c8301` vs `ed6672896` | aarch64 (host load 5-6; a second run at 3.6-6 gave 16.5 s) | x86_64 (load 9-12) |
| --- | --- | --- |
| wall | 15,507 ms (was 15,108, +2.6%) | 36,727 ms (was 36,614, +0.3%) |
| user + system | 15,400 ms (was 15,000, +2.7%) | 36,569 ms (was 36,470, +0.3%) |
| phase CPU ticks | 1,525 (was 1,436, +6.2%) | 3,790 (was 3,341, +13.4%) |
| execution allocation bytes | 7,604,416,086 (was 7,604,173,686, +0.003%) | 7,196,365,964 (was 7,196,326,931, +0.0005%) |
| allocation count | 35,370,855 (was 35,360,755, +0.029%) | 33,963,775 (was 33,962,150, +0.005%) |
| execution peak | 251,037,982 B | 226,638,422 B |
| max RSS | 425.8 MB (was 426.4 MB) | 426.0 MB (was 424.3 MB) |
| output SHA-256 | `f6adabb3…` unchanged | `e710c9c1…` unchanged |

The wall and CPU-tick rows are higher than the previous pin's record, uniformly across phases
(select +2-6%, merge +5-8%, relocate +7-10%, emit +10-14%) and not in one phase: three aarch64
runs at host load ~10-13, 5-6 and 3.6-6 gave 18.5 s / 1,591, 15.5 s / 1,525 and 16.5 s / 1,540
ticks, so that band is host clock/state noise rather than a code change (the only interpreter
side edits in #1792 are inline hints in `src/runtime/eval.rs`, `process.rs` and `source.rs`);
the deterministic rows (allocations, peak, output identity) are unchanged and both runs
ratcheted clean against the previous baseline. The previous `ed6672896` rows were recorded at
host load ~5, so read wall/ticks at this pin as +-5-10% context only.

## Pin `release-dab860e79` (#1793 hybrid toolchain, #1796 translator leaves)

`5cebcc0` pinned `release-dab860e792f35a7572ea62bf17bb08c4e81aa46e` (18 assets; #1793 generic
native-to-interpreted boundaries behind the opt-in `--hybrid` flag, #1796 translator leaves:
+50 default functions to 1,270/1,459 at 86.07% profile-weighted, hybrid 1,352/1,459 at 98.99%;
it does not carry #1798/#1803/#1800). sha256: aarch64-apple-darwin
`9dfc1d41…`/`8e4f8dd4…`, aarch64-linux-musl `ec02b302…`/`02a460a8…`, x86_64-linux-musl
`eb00eaca…`/`7d9ccff2…`. `595527e` refroze the lab locks for image
`xld-lab:20f569cce2034fb5`: x86_64 from a full lab rebuild on threadripper; the arm64 image
assembled from the previous lab image plus the release's verified aarch64-linux binaries;
`dev/lab/tools.sh check` passes.

Matrices at the pin are clean on both architectures: x86_64 dynamic 433/433, ladder 36/36 native
and 36/36 emulated, static 54/54, no recorded pass lost (`8286884`); aarch64 dynamic 395/395,
ladder 36/36 and 36/36 emulated, static 46/46, no recorded pass lost.

Runtime-only delta, x86_64 (quiet window, load 4.7-6.1) vs the previous pin `93c3c8301`:

| pin `dab860e79` vs `93c3c8301` (x86_64) | record | previous |
| --- | ---: | ---: |
| wall | 32,293 ms | 36,727 ms (-12.1%) |
| user + system | 32,097 ms | 36,569 ms (-12.2%) |
| phase CPU ticks | 3,074 | 3,790 (-18.9%) |
| execution allocation bytes | 7,196,540,898 | 7,196,365,964 (+0.002%) |
| allocation count | 33,971,066 | 33,963,775 (+0.02%) |
| execution peak | 226,638,102 B | 226,638,422 B |
| max RSS | 451.3 MB | 426.0 MB |
| output SHA-256 | `e710c9c1…` unchanged | unchanged |

The x86_64 interpreter-side runtime changes between the two pins (the #1793 `call_interpreted`
runtime, #1796's runtime additions) brought wall and CPU ticks down 12-19% with allocations and
output identical; phases select 13.5 s (was 16.6), merge 6.8 s (was 7.5), relocate 5.15 s (was
5.4), resolve 1.19 s (was 1.27), gc 1.52 s (was 1.89), layout 1.04 s (was 1.2). The aarch64 perf rows at this pin were not recorded: the mac host was
in exclusive windows through the interval and the next pin `release-351069fe4` superseded it (its
aarch64 rows are in the next section).

## Pin `release-351069fe4` (#1798 + #1806 codegen rounds 2-3, #1800, #1803)

`34a771f` pinned `release-351069fe4d2ffecf65c3eb77b41d8d5cde040b80` (18 assets): #1798 (typed-op
helper inlining, lazy checkpoint/fault spans, inline bytes reads), #1806 (`Shape::field_list_store`
and `Runtime::bytes_with_handover`), #1796 translator leaves, #1800 SharedMap u16, #1803 cfg-gate
fix. The review of that release in `tools.toml` verifies the digests; the lab image is
`xld-lab:164cb92e1a3da0b0` (`dev/lab/tools.sh check` passes on x86_64).

Matrix at the pin: x86_64 dynamic 433/433, ladder 36/36 native and 36/36 emulated, static 54/54,
no recorded pass lost. The default translation stays at 1,270 of 1,459 functions (86.07%
profile-weighted; `evaluation/native/coverage.tsv`); the native-execution gains are in the
generated code: six-kernel ratchet search 76 -> 11 ms, merge 60 -> 14 ms, and the hybrid-compiled
linker at this master runs the fixture in 1.73/1.78 s wall against 33.9/35.8 s interpreted
(`evaluation/native/README.md`, #1806 section).

Runtime-only delta, x86_64 (load 8-10) vs the previous pin `dab860e79`:

| pin `351069fe4` vs `dab860e79` (x86_64) | record | previous |
| --- | ---: | ---: |
| wall | 30,081 ms | 32,293 ms (-6.8%) |
| user + system | 29,936 ms | 32,097 ms (-6.7%) |
| phase CPU ticks | 3,050 | 3,074 (-0.8%) |
| execution allocation bytes | 7,196,474,723 | 7,196,540,898 (-0.0009%) |
| allocation count | 33,968,308 | 33,971,066 (-0.008%) |
| execution peak | 226,638,222 B | 226,638,102 B |
| max RSS | 424.3 MB | 451.3 MB |
| output SHA-256 | `e710c9c1…` unchanged | unchanged |

Phases (round 1): select 13.3 s, merge 6.6 s, relocate 5.3 s, gc 1.55 s, resolve 1.23 s, layout
1.03 s, dynamic 0.65 s, prepass 0.37 s, emit 0.36 s.

aarch64 at the pin (matrix 395/395, 36/36, 36/36, 46/46, no pass lost): wall 18,502 ms / 1,740
ticks, execution allocation bytes 7,604,325,102 (was 7,604,416,086, -0.001%), count 35,367,064
(was 35,370,855, -0.01%), peak 251,037,942 B unchanged, output SHA `f6adabb3…` unchanged,
ratchet clean. **The aarch64 wall/ticks rows were taken while the shared mac host was busy
(host load 11-33 during the run; round 3 of the same run took 27.9 s) and sit +19% / +14% above
the dab860e79 record (15.5 s / 1,525 ticks at host load ~5) — read them as load-inflated context
only; a quiet-window re-record is queued. The deterministic rows are load-insensitive.** The
instrumented full-link
speedups from the codegen rounds are measured directly by the native translator harness
(`evaluation/native/README.md`): default native 5.89 s wall vs interpreter 30.1 s at `351069fe4`
(5.1x), hybrid 1.73 s vs 33.9 s (~20x).

## Pin `release-7455894643` (#1804 net.wait_any, #1805 guest-memory ownership)

`1eb9447` pinned `release-7455894643bc47e87b0b9a108772652d0dbc5203` (18 assets): #1804
`net.wait_any`, #1805 guest-memory ownership (XSH-731), on top of the previous pin's #1798/#1806
codegen rounds and #1800/#1803 (`351069fe4`), plus the docs commits #1808/#1809. Lab image
`xld-lab:ba1bb90d79832760`; the x86_64 rebuild and lock are recorded (`4f677ec`), the aarch64
lock at `17b5cac`.

x86_64 at the pin: matrix 433/433 dynamic, 36/36 ladder native, 36/36 emulated, 54/54 static, no
recorded pass lost. Perf at load 5.3-9.5: **wall 32,221 ms / 3,125 ticks**
(`select` 1,400, `merge` 664, `relocate` 535, `gc` 153, `resolve` 111, `layout` 104, `dynamic` 63),
vs 30,081 / 3,050 at `351069fe4` (+7.1% wall, +2.5% ticks — spread a few percent across every
phase with host load ~9 at the start of the run; the gate passed and allocations and output are
unchanged: 7,196,511,491 B / 33,969,840 count (+0.0005% / +0.004% vs the previous pin), peak
226,638,054 B, output SHA `e710c9c1…` identical). Quality baseline at the pin (load 17.9-30):
search 5,518/18/6 ms, adler 705/35/<1, wordmix 1,475/4/1, listsum 92/2/<1, elfread 2,860/33/1,
merge 6,597/14/5 — the interpreter column ran +13-28% above the `351069fe4` record because the
host was busy, so the native values are noisy context only (search 11 -> 18 ms is load, not a
regression: the same binary's ratio to Rust stayed 3x). `coverage.tsv` at the pin: 1,270 of 1,459
(86.07% weighted). The default chain at `7455894643` is the `cb52a26cf`-class result (1,270
functions).

aarch64 at the pin: matrix 395/395 dynamic, 36/36 ladder native, 36/36 emulated, 46/46 static,
no recorded pass lost. The aarch64 perf row was re-recorded in a quiet slot (host load 4.7-5.1,
in-VM 0.22-0.53): **wall 15,551 ms / 1,472 ticks** (`select` 2,381, `merge` 4,353, `relocate`
4,287, `gc` 975, `resolve` 742, `layout` 750, `dynamic` 371, `prepass` 232, `emit` 521), vs the
load-caveat `351069fe4` record 18,502 / 1,740 and `dab860e79` 15,507 / 1,525; allocations
7,604,524,629 B / 35,375,379 count (+0.0026% / +0.02% vs `351069fe4`), peak 251,037,974 B,
output SHA `f6adabb3…` identical, verify/behavior/compare ok, ratchet clean. This row supersedes
the load-caveat `351069fe4` aarch64 record.

## Pin `release-866a71b52` (#1810 warm prepared cache, #1812 docs)

`931fddc` pinned `release-866a71b5236e0be59e059eba16abb8e79a5d4c27` (18 assets): #1810 warm
prepared-cache work (seal/proof digest reuse, bulk scalar column decode, first-call cuts in
`indexed/full/*`; no codegen or native-lex runtime change) and #1812 docs, on top of
`7455894643`. Lab image `xld-lab:a8529767156a9a89`; both locks refrozen in `639064f` (x86_64
xsh `6c091cb5…` xsht `8858c381…`, aarch64 xsh `4f289937…` xsht `8dcaf442…`).

x86_64 at the pin: matrix 433/433 dynamic, 36/36 ladder native, 36/36 emulated, 54/54 static,
no recorded pass lost. Perf at host load 3.2-4.6 (in-VM 3.6-4.6, 3 rounds 32,572 / 32,556 /
33,410 ms): **wall 32,572 ms / 3,129 ticks** (`select` 1,367, `merge` 682, `relocate` 539,
`gc` 161, `resolve` 114, `layout` 105, `dynamic` 64), within host-state noise of `7455894643`
(32,221 / 3,125 at load 5-9); allocations **7,170,659,356 B / 33,844,094 count** (-0.36% /
-0.37%), peak 225,038,982 (-0.71%), output SHA `e710c9c1…` identical, ratchet clean. Quality
baseline re-recorded at the pin (in-VM load 9-18): search 4,747/14/5 ms, adler 617/31/0,
wordmix 1,409/3/1, listsum 88/3/0, elfread 2,747/34/1, merge 6,621/12/5 (interpreter / native /
Rust; the interpreter column matches or beats `7455894643`'s 5,518/705/1,475/92/2,860/6,597, so
the record is not load-inflated; native within the 1.6x bound on every kernel).

aarch64 at the pin: matrix 395/395 dynamic, 36/36 ladder native, 36/36 emulated, 46/46 static,
no recorded pass lost. The perf row was re-recorded in a short slot once Transfusion's run-c
finished (host load 3.61→2.86, in-VM load 0.43/0.5; a first attempt at load 4.56 while run-c
was still running gave 16,684 / 1,562 and was overwritten): **wall 15,886 ms / 1,493 ticks**
(rounds 15,880 / 15,886 / 15,930 ms; `select` 2,427, `merge` 4,366, `relocate` 4,350, `gc`
984, `resolve` 749, `layout` 759, `dynamic` 375, `prepass` 232, `emit` 563, total 14,933 ms),
vs 15,551 / 1,472 at `7455894643` (+2.2% wall / +1.4% ticks, host noise); allocations
**7,585,309,952 B / 35,307,441** (-0.25% / -0.19%), peak 249,425,510 (-0.64%), output SHA
`f6adabb3…` identical, verify/behavior/compare ok, ratchet clean.

`coverage.tsv` header at the pin (`xld=4f9759c pin=866a71b52 translator=7b8199fdc`): 1,270 of
1,459 functions compiled (86.07% weighted), same compile set. Whole-program/hybrid gates were
last run at `351069fe4` and `554579b72`; the intervening compiler changes are runtime-only.

## Pin `release-df05e890c` (#1815 signal relay, #1820/#1821 runtime profiler, #1813 Crabc 68c0a7d5 pin, #1822)

`c7cb491` pinned `release-df05e890cc1d518343944e3108c311a11b852ac7` (18 assets): XSH-738's
in-runtime native/hybrid profiler (#1820 sampling + `XSH_NATIVE_PROFILE`, #1821 `xsht
profile`; validated against the GDB stop-sampler in `evaluation/native/README.md`), #1815
signal relay, #1813 the Crabc `68c0a7d5` pin and #1822. `release-7c7137dd1…` (adds #1819
record construction) published later and is the next incremental bump. Lab image
`xld-lab:7d510da222244a32`; both locks refrozen in `a456528` (x86_64 xsh `3ceef778…` xsht
`b9e92bad…`, aarch64 xsh `97d93e15…` xsht `d00df57e…`).

x86_64 at the pin: matrix 433/433 dynamic, 36/36 ladder native, 36/36 emulated, 54/54 static,
no recorded pass lost. Perf at max host load 8 (in-VM load 8, 3 rounds 29,183 ms): **wall
29,183 ms / 2,889 ticks** (`select` 1,348, `merge` 636, `relocate` 502, `layout` 116,
`gc` 98, `dynamic` 51, `resolve` 43, `prepass` 37, `emit` 36; mold 124 ms, 39.6 MiB);
allocations **6,800,964,726 B / 31,593,740** (-5.2% / -6.7% vs `866a71b52`), peak 213,282,638
(-5.2%), output SHA `e710c9c1…` identical, ratchet clean. Quality baseline re-recorded at
host load 2.06: search 4,655/17/4 ms, adler 588/31/0, wordmix 1,406/4/1, listsum 82/4/0,
elfread 2,542/32/1, merge 6,187/12/4 (interpreter / native / Rust; native within the 1.6x
bound on every kernel).

aarch64 at the pin: matrix 395/395 dynamic, 36/36 ladder native, 36/36 emulated, 46/46
static, no recorded pass lost. The aarch64 perf row stays the `866a71b52` record for now:
every slot at this pin ran under Transfusion's VM load (host load 10-20; a record gave
27,298 ms / 2,726 ticks, ~1.8x inflated across all phases and was reverted), so it is
re-recorded in the next quiet slot.

`coverage.tsv` header at the pin (`xld=c7cb491 pin=df05e890c translator=df05e890c`):
`native-lex package` compiles 1,273 of 1,463 functions (87.01%); the profile-derived
weighted columns remain from the `866a71b52` profile run.

### `release-7c7137dd1` (#1819 record construction) — incremental bump at `c0e7ced`

`c0e7ced` bumped the pin to `release-7c7137dd1b086b7ac280bb64c00ca0c1fb177fd1` (adds #1819
record construction on top of `df05e890c`; the xld tree is identical, only `tools.toml`
changed). Locks refrozen at `0f3c642` (x86_64 xsh `9772d223…` xsht `cb7b27b1…`, aarch64 xsh
`f901af9c…` xsht `2c12fae5…`); lab image `xld-lab:cb1dd505a5154b58`. Matrices clean at the
pin: x86_64 433/433 · 36/36 · 36/36 · 54/54 and aarch64 395/395 · 36/36 · 36/36 · 46/46, no
recorded pass lost. x86_64 perf re-recorded at host load ~4–9 (`da458dd`): wall **32,956 ms
/ 3,157 ticks** (`select` 1,488, `merge` 677, `relocate` 558, `layout` 125, `gc` 107,
`dynamic` 52, `resolve` 47, `prepass` 39, `emit` 40; +9% ticks vs the df05 record at load 8,
within host noise), allocations **6,875,498,142 B / 27,805,750**, peak 199,653,734: #1819
trades 3.8M fewer allocation events (−12% count) for +1.1% bytes; output SHA `e710c9c1…`
identical. Quality baseline re-recorded at the pin (search 4,601/16/4, adler 598/29/0, wordmix
1,430/4/1, listsum 79/2/0, elfread 2,587/33/1, merge 6,613/14/5 ms). Coverage header
`c0e7ced`/`7c7137dd1`: 1,273 of 1,463 functions compiled (87.01%). The aarch64 perf row was
re-recorded in a short quiet slot (in-VM load 4–5; host load ~5 at start, rising):
wall **16,220 ms / 1,504 ticks** (rounds 3; `merge` 460, `relocate` 464, `select` 269,
`layout` 86, `gc` 67, `emit` 58, `dynamic` 33, `resolve` 31, `prepass` 24; vs 15,886 ms /
1,493 ticks at `866a71b52`, +2.1% wall / +0.7% ticks — host noise), allocations
**7,307,183,747 B / 29,486,257** (−3.7% bytes / −16.5% count; the memory round and #1819),
peak 213,611,718 (−14.4%), output SHA `f6adabb3…` identical, mold 108 ms / 37.6 MB, ratchet
clean.

## Pin `release-72cf45b24` (#1829 XSH-741 memory, #1835 wall fix, #1833/#1836 native-lex, #1831/#1832/#1834)

`091b78b` bumped the pin to `release-72cf45b24b4dbb02ef9ff7f34cef86637dbacdd2` (19 assets;
#1829 XSH-741 memory — alloc bytes −54 % / COW −82 % on the hybrid link, #1835 Ground-check
wide-record fix — tinyspy parse 814 → 428 ms, #1833 step 3a + #1836 step 3b native-lex
(module-binding captures via linked units), #1832 macOS fd fix, #1831, #1834; Crabc
release-9e3b3d6c). `aa8fe84` froze the locks (x86_64 `/opt/xsh/xsh a0a332d4…`, `xsht
3c94380c…`; aarch64 `xsh 5522a8d7…`, `xsht d4b7d73f…`) and the quality baseline; lab image
`xld-lab:f96f026113791b92`. Matrices clean at the pin: x86_64 433/433 · 36/36 · 36/36 ·
54/54 and aarch64 395/395 · 36/36 · 36/36 · 46/46, no recorded pass lost.

x86_64 perf re-recorded at max host load 12 (`07e5815`): wall **34,412 ms / 3,475 ticks**
(`select` 1,661, `merge` 756, `relocate` 588, `layout` 136, `gc` 117, `dynamic` 58,
`resolve` 50, `prepass` 44, `emit` 41; +4.4 % wall / +10 % ticks vs 7c7 recorded at load
4–9 — host-load noise), allocations **6,685,130,017 B / 27,393,065** (−2.8 % bytes /
−1.5 % count vs 7c7), peak **142,337,262** (−28.7 %: the #1829 memory work), output SHA
`e710c9c1…` identical, ratchet no regression. The 519,472 KiB (`max_rss_bytes` 531,939,328)
reported for this interpreted row is **not the link's working set**: it is the interpreter's
module-preparation high-water at `enter` (`VmRSS`/`VmHWM` 520,048 KB before any link phase,
`VmRSS` 111,724 KB by `load`); the interpreted link itself runs at 111–199 MB. The
hybrid native-program on the same argv has `enter` at 77 MB RSS (HWM 144 MB) and its real peak
is **774 MB at `emit`** — the phase RSS table and the memory round are in
[`evaluation/buildlib/README.md`](../evaluation/buildlib/README.md) and below.
Quality baseline re-recorded: search 4,714/17/4 ms (interpreter / native / Rust), adler
625/34/0, wordmix 1,685/5/0, listsum 90/4/0, elfread 2,833/36/1, merge 6,493/15/5. Coverage
header `091b78b`/`72cf45b24`: 1,278 of 1,465 functions compiled (87.24 %).

The aarch64 perf row stays the 7c7 record: no quiet window was available at this pin, and two
records under fleet load were load-inflated and reverted — at in-VM load 7.3–9.5 33.3 s / 2,718
ticks, at in-VM load 13–15 50.5 s / 4,574 ticks, against 16.22 s / 1,504 ticks at load 4–5
(output `f6adabb3…` identical, `verify`/`compare` ok). The deterministic allocation counters
from those runs do move: **7,081,762,110–7,082,065,557 B / 28,991,494–29,004,123** (−3.1 % /
−1.7 % vs 7c7) and peak **150,025,526** (−29.8 % — #1829 memory), RSS 527–530 MB (vs 568 MB).

Hybrid conformance at the pin (the release carries the 3a+3b native-lex): `--hybrid` compiles
**1,368 of 1,465** functions (63 boundary sites in 31; #1833 + #1836 admit module-binding
captures through linked units, so `dynamicout.parts`, `assemble.linker_object`, `link.build`,
`link.link_here`, `link.resolve_pre` and four more compile) and the hybrid matrix is clean
(433/433 · 36/36 · 36/36 · 54/54). On the w1 musl bundle (3-way A/B, 2 rounds, output
`a86434b6262c1ba2…` identical): `dynamic` **3.345 / 3.341 → 1.575 / 1.531 s** (−53 / −54 %;
3b-only 2.105 / 2.134), `gc` 180 / 171 → **125 / 120 ticks**, phase total 12.248 / 12.085 →
**10.664 / 9.976 s**, wall 21.21 / 20.47 → 19.62 / 18.76 s, user CPU 20.15 / 19.71 →
18.31 / 18.01 s, peak RSS 1,049,648 / 1,051,712 → **773,556 / 773,764 KB (−26 %)**; `icf`
unchanged (1.42 / 1.43 s).

## Memory round at `release-72cf45b24`: emit temporaries (`a731256`)

The hybrid working set at the pin peaks in `emit` (774 MB on the w1 musl bundle; RSS by phase in
[`evaluation/buildlib/README.md`](../evaluation/buildlib/README.md)): `pack` ends at 631 MB and
`serialize` lifts it by ~145 MB, then the relocation clear drops it back to 677 MB. A temporary
`serialize_probe` build with `XLD_TIMING` marks inside `serialize` split that +145 MB into
`symbols.build` +59 MB (symbol/strtab structures), `sections.tail` +2 MB and `bytes.zero(41.88
MB)` +75 MB (the Vec→Arc double allocation in the runtime), with the in-place `with_bytes` fill
loop at +0 — so the peak is allocator-resident pages rather than a leak, and the runtime
allocation pattern (zero/concat double-peak) sets the floor.

`a731256` releases what is dead before the tables and the image exist: `relocate` and `pack` run
in one `relocate_and_pack` proc so the relocated pieces (~33 MB of content plus their lists) die
with its frame, and the object relocation tables (~96 MB) are cleared before `serialize` unless
`--z-rewrite-endbr` is set (that path still reads them and clears after the rewrite, as before).
On the w1 musl hybrid (4 runs vs 8 baseline runs at load 3.7–10, output `a86434b6262c1ba2…`
identical): peak RSS **766,444 KB mean (765,368–767,536) vs 775,000 KB (769,760–779,400), −8.6
MB / −1.1 %**; output sizes, phases and allocations unchanged.

Two variants were measured and rejected: writing the symbol table in place
(`bytes.zero(24×(n+1))` + `bytes.with_le` per field instead of a small `Bytes` per field) and
scoping `packed` to a block so it dies before `stamp`. Each measured within ±11 MB of baseline
with no consistent sign (in-place +11 MB with function-scope `packed`, −11 MB with block-scope;
block-scope `packed` +11 MB with the old encoder) — the per-binary spreads are tight (±1 MB) but
the sign flips with unrelated code changes, i.e. allocator page placement, not a real saving.

After the static-Exec RELRO layout (`bec088b`), the runtime fixture (a static Exec linked `-z
norelro`) takes the donor's regular section order, so its output sha changes while the size
stays: both `conformance/perf.tsv` rows were re-recorded — x86_64 35,762 ms / 3,418 ticks (prior
34,412 / 3,475), output sha `15be7c19…` (6,393,920 B), allocations 6,685,447,089 B / 27,404,504,
peak 142,337,430; aarch64 in a quiet slot (load 3) 16,195 ms / 1,505 ticks (prior 1,504),
output sha `be6a5ae5…` (6,823,728 B), allocations 7,081,718,854 B / 28,987,623, peak 150,025,718.
`compare.xsh` now reports equivalent semantics for the fixture against mold. `verify.xsh
--no-relro` is the opt-out for links that ask for `-z norelro` (the fixture and the bald/native
evaluations do).

XSH-side notes (runtime, not XLD): `bytes.zero` and `bytes.concat` allocate a `Vec` then copy
into an `Arc` (2× transient for the 42 MB image); interpreter block-scoped locals and
`build_report`'s frames (that proc is refused for an `ExprModuleCall`, so the emit block runs
interpreted) keep page high-water at the runtime's allocation pattern; the allocator retains
freed pages instead of purging them. The deterministic counters already show the #1829 gain
(execution peak 142 MB, −29 %), and further RSS work is in the runtime, not the linker source.

## Hybrid phase round: `icf.fold` compiled (`40f5e35`)

`icf.fold` was the largest interpreted function on the complete XSH link's hot path: it
called `symbols.resolve` (a module call the native-lex translator refuses as "the captured
variable symbols") and `Bytes.md5` (a method it does not translate). `40f5e35` has `link.xsh`
pass the resolution it already computes for `versioning.apply` into `icf.fold`, and moves
the content bucket hash into a small `content_key` helper that stays interpreted and is
entered through a verified boundary, leaving the bucket keys unchanged. `--hybrid` now
compiles 1,357 of 1,465 functions (was 1,356 of 1,464), 34 boundary sites in 25 functions.

Measured on threadripper (2 alternating rounds, hybrid native-program at `40f5e35` vs
`1c6bf64`, the w1 musl bundle argv, 3,480 args, output `a86434b6262c1ba2…` / 41,877,368 B
identical): `icf` **4.056 / 3.938 → 1.370 / 1.481 s**, phase total **15.689 / 15.458 →
12.754 / 12.694 s**, user CPU 24.46 / 23.82 → 20.99 / 21.06 s (wall 25.55 / 24.70 →
21.83 / 21.91 s at host load 7–9; RSS 1,023–1,024 → 1,057–1,060 MB). The remaining largest
phases are `dynamic` 3.51–3.74 (`parts` still interpreted: it uses the `dynsec` module),
`gc` 1.76–1.83, `relocate` 1.54, `icf` 1.37–1.48, `resolve` 1.22–1.24. `make check` 966,
purity clean; x86_64 matrix 433/433 · 36/36 · 36/36 · 54/54 and aarch64 395/395 · 36/36 ·
36/36 · 46/46, ratchet clean both.

## Pin `release-cca95d9c2` (native-lex steps 3c/3d, utility and native-kit integration, Darwin release workflow)

`2dafa05` refreshed the pinned xsh/xsht pair from `release-72cf45b24` to
`release-cca95d9c25df1948ff1ee8a12a5005c6baa0d38c` (published 2026-12-31 17:30Z, 14 Linux assets;
its aarch64-apple-darwin assets are built by the separate `release-darwin.yml` workflow and were
still queued, so the Darwin pair moved from 72cf45b24 to
`release-7090295ae036591a25176bbe95725d6a34a48955`, the newest release that carries them: xsh
24,310,672 B `d5b330d2…`, xsht 34,106,896 B `a13adc72…`). It carries native-lex step 3c (#1842
`ExprModuleCall`) and 3d (#1841), the utility and native-kit integration series (#1847, #1850,
#1873–#1880, #1884–#1894) and the Darwin release split (#1884). Linux binaries: xsh
x86_64-linux-musl 31,839,464 `d966354e…`, aarch64-linux-musl 25,181,896 `acfae7c1…`; xsht
x86_64-linux-musl 48,075,240 `f62b9f6c…`, aarch64-linux-musl 36,083,144 `f0502c11…`. `d40af15`
froze the locks (x86_64 `/opt/xsh/xsh d966354e…`, `xsht f62b9f6c…`; aarch64 `xsh acfae7c1…`,
`xsht f0502c11…`); lab image `xld-lab:28cdadb915d69262`. Matrices clean at the pin: x86_64
433/433 · 36/36 · 36/36 · 54/54 and aarch64 395/395 · 36/36 · 36/36 · 46/46, ratchet no recorded
pass lost; `make check` on the Darwin pair 968 passed, purity clean.

x86_64 perf re-recorded at host load 8–26 (`f3b4486`): xld wall **36,206 ms** (rounds 35,267 /
36,206 / 54,410 — round 3 contended), phase CPU ticks **3,383** (round 1; 72cf45b24: 35,762 ms /
3,418 at load 4–9), allocations **6,685,143,665 B / 27,391,862** (flat), peak **142,337,590**,
output SHA `15be7c19…` identical, ratchet no regression. aarch64 perf re-recorded in a quiet slot
(sentry, in-VM load 1; `57bc89b`): wall **15,713 ms**, phase CPU ticks **1,499** (was 16,195 ms /
1,505), allocations 7,082,111,502 B / 29,003,854 and peak 150,025,558 flat, output SHA
`be6a5ae5…` identical.

Quality re-recorded at host load 18–29 (`4d91e26`): search 5,481/19/5 ms (interpreter / native /
Rust), adler 711/36/0, wordmix 1,676/4/1, listsum 102/1/0, elfread 3,260/39/1, merge 7,268/13/5;
checksums unchanged; the interpreter column is up ~15% (the load signal) and native stays within
host-state noise of 72cf45b24. Coverage header `2dafa05`/`cca95d9c2` (`6ae09e6`): **1,280 of
1,467** functions compiled (87.25%), **87.41%** of exclusive time in compiled functions (was
1,273 of 1,463, 86.07%); 27 of the top 30 hotspots compile. Hybrid `--hybrid` compiles **1,376
of 1,467** functions, 65 boundary sites in 30 functions (was 1,368 of 1,465, 63 sites in 31).

## Pin `release-9dd90cb10f` (M3: darwin.hv Hypervisor.framework module, verified executable-byte cache, #1908 hv test fix, #1899, #1905, #1901/#1904)

`4bcb1de` converged the whole pin on `release-9dd90cb10f2abd04420fc06fe99a5418b279f99a`
(19 assets: x86_64-linux-musl, aarch64-linux-musl, aarch64-apple-darwin and the paired portable
release), dropping the previous pin's `cca95d9c2` Linux + `7090295ae0` Darwin split and
superseding an unreleased 8303f25fb target. Linux: xsh x86_64-linux-musl 32,149,608
`e5aba37f…`, aarch64-linux-musl 25,337,800 `83c6d1f7…`; xsht x86_64-linux-musl 48,425,704
`2d792c24…`, aarch64-linux-musl 36,334,024 `e1ea61ce…`. Darwin: xsh aarch64-apple-darwin
24,560,688 `dd41deaf…`, xsht 34,588,384 `a10f7fa2…`. Locks: the aarch64 file was written in
the 9dd90cb10f lab (`xld-lab:4dada226fed03269`); the x86_64 digest lines are set from the
release digests (the x86_64 lab image still awaits a rebuild once threadripper is free).

XSH-side changes the release carries since `cca95d9c2`: the darwin.hv module
(Hypervisor.framework capability module, #1899) with the hv_vm_create Unsupported-accepting
test fix (#1908), the verified executable-byte cache (`src/native_executable_cache.rs`,
xsh-root), #1899/#1905/#1901/#1904, on top of 8303f25fb's #1857 (trusted prepared-image hit
preparation ~37 → 10 ms, decode 29 → 3.7 ms), #1852 (bytes.zero/concat Arc-direct: bytes.zero
peak 83.76 → 41.88 MB, concat 125.6 → 83.8 MB), #1849 (residual parser 320 → 224 ms/pass),
#1896 and #1880/#1887 (width-preserving record spreads; call-site analysis reuse).
`21713c4` re-recorded the aarch64 runtime-fixture perf row.

Sentry (macOS arm64, native linux/arm64 containers through ctrs) at this pin:

- `make check` with the Darwin pair at 9dd90cb10f: 968 passed, 0 failed, 0 skipped; purity 123
  modules clean.
- aarch64 matrix clean: dynamic 395/395 · ladder 36/36 · emulated ladder 36/36 · static 46/46;
  ratchet no recorded pass lost.
- aarch64 runtime-fixture perf (`21713c4`, quiet slot): wall **15,000 ms**, phase CPU ticks
  **1,400** (cca95d9c2: 15,713 ms / 1,499), allocations **7,068,370,448 B / 28,429,529**
  (−0.19 % / −1.96 %), peak 150,032,270, output SHA `be6a5ae5…` identical, ratchet no
  regression.
- Complete XSH runtime link (aarch64-unknown-linux-musl stock-musl bundle built from XSH
  9dd90cb10f: 3,570 objects, 101,106,168 B; mold 3.1.0 flat relink oracle `2134b663…`,
  37,735,000 B). Hybrid xld from `native-lex package --hybrid src/main.xsh` at the pin (1,376
  of 1,467 functions compiled; 65 boundary sites in 30 functions): output 37,190,880 B
  `a0052a84…` (544,120 B smaller than mold, −1.44 %), `verify.xsh` clean on both outputs,
  `compare.xsh` equivalent semantics (segments 10, sections 30, symbols 129,559, entry
  4,139,248). Direct exec, objects on local disk, host load 3.5–5.5 (three runs): wall
  **5.27–5.37 s**, user 5.15–5.20 s, sys 0.26–0.29 s, peak RSS **639,824–642,140 KB**,
  phase CPU ticks 444 of a 5.1 s phase wall: relocate 0.63, layout 0.77, icf 0.72, gc 0.70,
  resolve 0.58, select 0.45, dynamic 0.31, load 0.32, emit 0.25, merge 0.23, prepass 0.18,
  publish 0.05, stamp 0.01 s. The mold oracle on the same argv: 0.20 s wall, 0.015 s user,
  18.8 MB peak RSS. An earlier 8303f25fb measurement (17.80 s / 619 MB) was taken at host load
  ~40 and is superseded: re-run at the same low load, 8303f25fb is 5.29–5.67 s /
  634,888–641,932 KB (output 37,040,264 B `fa45a2cf…`), so 9dd90cb10f is equal in time and
  ~+5 MB in peak RSS. The previous recorded aarch64 w1 hybrid peak RSS was 922–933 MB (at
  `6053696`) and 1,107–1,127 MB before it.
- Native compilation latency (`native-lex package src/main.xsh` on xld main, sentry arm64,
  host load ~12): at 9dd90cb10f `--hybrid` wall 1.53 s / user 1.36 s (1,376/1,467 compiled),
  default wall 1.29 s / user 1.07 s (1,280/1,467 compiled, 187 interpreted), peak RSS
  524–525 MB; 8303f25fb at the same load 1.55 / 1.34 and 1.34 / 1.07 (peak RSS 639 MB);
  cca95d9c2 (load 16–18) 13.40 / 12.85 and 12.35 / 11.87 → **9.6× / 11.1× wall / user
  (default) and 8.8× / 9.4× (`--hybrid`) vs cca95d9c2**, 8303f25fb ≈ 9dd90cb10f.

Threadripper (x86_64) at this pin, after the owner released the host: the M3 lab image
(`xld-lab:4dada226fed03269`, the same tag on both hosts) was rebuilt and `tools.sh check`
passes, confirming the two x86_64 lock digest lines. Matrix clean: dynamic 433/433 · ladder
36/36 · emulated ladder 36/36 · static 54/54, ratchet no recorded pass lost.
x86_64 perf re-recorded at host load 17–21 (`1d37577`): wall **44,981 ms**, phase CPU ticks
**4,143** (round 1; the cca95d9c2 record was 36,206 ms / 3,383 ticks at load 8–26 — this record
is load-inflated), deterministic execution allocations **6,672,463,854 B / 26,914,170**
(−0.19 % / −1.74 % vs cca95d9c2), peak 142,348,406, output SHA `15be7c19…` identical, ratchet
no regression. Quality re-recorded at host load 17 (`9744bd6`): search 5,700/18/5 ms
(interpreter / native / Rust), adler 708/39/0, wordmix 1,708/3/0, listsum 94/1/0, elfread
3,000/38/1, merge 8,598/14/6; checksums unchanged; 9 of 10 kernel functions compile (a first
sample at load 45 was re-run). Coverage header `4bcb1de`/`9dd90cb10f` (`0ba8f35`): **1,280 of
1,467** functions compiled (87.25 %), **85.40 %** of exclusive time in compiled functions
(cca95d9c2: 87.41 %), 27 of the top 30 hotspots compile.

## Pin `release-07c42cdad` (#1944 XSH-777 recursive functions compiled, #1948 parse_as/emit_lines, #1946 XSH-784 stream field facts, #1943 XSH-778 clone traffic, #1939/#1940/#1936/#1937/#1938/#1934/#1933/#1932/#1929/#1928/#1941/#1947/#1949)

`b2df721` pinned `release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` (19 assets: Linux x86_64 and
aarch64, aarch64-apple-darwin, paired portable release). Linux: xsh x86_64-linux-musl 32,182,120
`f3a93bb7…`, aarch64-linux-musl 25,407,432 `79651dcc…`; xsht x86_64-linux-musl 48,603,752
`d022ec7b…`, aarch64-linux-musl 36,482,248 `4637d893…`. Darwin: xsh aarch64-apple-darwin
24,577,152 `4b0022dd…`, xsht 34,753,840 `111bdd5d…`. Locks: the aarch64 file was written in the
07c42cdad lab (`xld-lab:53dca24064aed4ed`, same tag on both hosts) and the x86_64 digest lines
written from the release digests match the rebuilt x86_64 lab (`tools.sh write` left the file
unchanged; `tools.sh check` passes).

The release carries since `9dd90cb10f`: #1944 XSH-777 (compile recursive functions directly —
the native-lex headline), #1948 (parse_as and emit_lines compiled on XTS), #1946 XSH-784
(prove field facts on temporary stream receivers), #1943 XSH-778 (slot-fill/assignment clone
traffic), #1940 XSH-780 recursive enum sharing, #1939 XSH-776 btreemap iteration, #1936
XSH-774 image decode, #1937 XSH-775 lowered-value fits, #1938 XSH-783 plain return error,
#1934 XSH-772 module handles, #1932 XSH-771 captured toplevel, #1933 XSH-782 wait-children
order, #1929 XSH-779 duplex poll, #1928 XSH-781 sigterm prompt, #1941/#1947 (xsht test-impact
selection), #1942 (XSH-784 record), #1949 (macOS non-UTF-8 test gate). #1950 (xsht impact-run
phase report) landed after this release, in `release-f129a622e`.

Checks at the pin:

- `make check` with the 07c42cdad Darwin pair: 968 passed, 0 failed, 0 skipped; purity 123
  modules clean.
- aarch64 matrix clean: 395/395 · 36/36 · 36/36 · 46/46, ratchet no recorded pass lost. x86_64
  matrix clean: 433/433 · 36/36 · 36/36 · 54/54, ratchet no recorded pass lost.
- aarch64 runtime-fixture perf: ratchet passes at in-VM load 2.5–3.3 (host ~12–19) — wall
  20,244 ms / 1,896 ticks (load-inflated; the `9dd90cb10f` record stands at 15,000 ms /
  1,400 ticks), allocations 7,069,142,047 B / 28,461,477 (+0.01 % / +0.11 %), peak 150,062,078,
  output `be6a5ae5…` identical; no quiet slot during the pass.
- x86_64 perf re-recorded at host load 24–43 (`434223e`, load-inflated): wall 55,980 ms / 5,748
  phase CPU ticks (round 1; the `9dd90cb10f` record was 44,981 ms / 4,143 ticks at load
  17–21), deterministic execution allocations 6,672,508,958 B / 26,914,471 (flat vs
  6,672,463,854 / 26,914,170), peak 142,380,982, output `15be7c19…` identical, ratchet no
  regression.
- x86_64 quality (`7a4a786`): search 5,599/18/6 ms (interpreter / native / Rust), adler
  727/37/0, wordmix 1,704/2/1, listsum 107/1/0, elfread 3,285/35/1, merge 7,599/14/6; checksums
  unchanged; 9 of 10 kernel functions compile.
- Native coverage (`d86beaf`): **1,395 of 1,467** functions compiled (95.09 %), **99.26 %** of
  exclusive time in compiled functions (9dd90cb10f: 1,280 of 1,467, 85.40 %); 72 interpreted
  (was 187). Hybrid `--hybrid` compiles **1,430 of 1,467** functions with **228 boundary sites
  in 78 functions** (was 1,376 of 1,467, 65 sites in 30): the recursive-function admission
  compiles 54 more functions and turns recursive self-calls into verified interpreted
  boundaries (the boundary count rises accordingly).

## Pin `release-41cbb6462` (#1950 xsht impact-run phases, #1952 percent_encode and regex general categories, #1956 XSH-785 kill-group EPERM)

`6cdf6cc` pinned `release-41cbb6462292222b24fbe1f27fd626b5ab5a3263` (19 assets: Linux x86_64 and
aarch64, aarch64-apple-darwin, paired portable release; published 04:15:32Z). Linux: xsh
x86_64-linux-musl 32,186,856 `1e30ebac…`, aarch64-linux-musl 25,410,632 `ec932b40…`; xsht
x86_64-linux-musl 48,615,912 `e74fc504…`, aarch64-linux-musl 36,495,048 `881db14b…`. Darwin:
xsh aarch64-apple-darwin 24,577,168 `aac252f4…`, xsht 34,770,368 `4ede326d…`. Locks: the aarch64
file was written in the 41cbb6462 lab (`xld-lab:789840422ee506f9`, same tag on both hosts) and
the x86_64 digest lines written from the release digests matched the rebuilt x86_64 lab
(`tools.sh write` left the file unchanged; `tools.sh check` passes).

The release covers since `07c42cdad`: #1950 (xsht impact-run phases), #1952 (str
`percent_encode` and regex Unicode general categories), #1956 (XSH-785: treat EPERM as gone
after reaping the group leader), the perf change that releases prepared programs during xsht
test listing, and the docs tickets #1951, #1953, #1957. It is the newest complete 19-asset
release; the newer cuts `752192c27` (#1963 XSH-730 sharedmap u16) and `19a871927` (#1961 XSH-788
EPERM) have Linux assets only while their Darwin builds wait. `crabc.lock` keeps the Crabc
static receipts it qualified against (their `xsh_revision` is receipts provenance, not the XSH
binary pin).

Checks at the pin:

- `make check` with the 41cbb6462 Darwin pair: 970 passed, 0 failed, 0 skipped; purity 123
  modules clean; ledger 92 units consistent.
- aarch64 matrix clean: 395/395 · 36/36 · 36/36 · 46/46, ratchet no recorded pass lost. x86_64
  matrix clean: 433/433 · 36/36 · 36/36 · 54/54, ratchet no recorded pass lost.
- aarch64 runtime-fixture perf: the first ratchet run at host load ~13–20 grew to 2,937 ticks
  (2.1×, load); re-run at in-VM load 0 (host ~6–11) it passed — wall 20,556 ms / 1,951 ticks
  (load-inflated; the `9dd90cb10f` record stands at 15,000 ms / 1,400 ticks), allocations
  7,068,456,707 B / 28,431,202, peak 150,061,902, output `be6a5ae5…` identical; no quiet slot
  during the pass.
- x86_64 perf re-recorded at host load 8–10 (`3f85327`): wall 32,020 ms / 3,163 phase CPU ticks
  (round 1; `07c42cdad`: 55,980 ms / 5,748 ticks at load 24–43, `9dd90cb10f`: 44,981 / 4,143 at
  load 17–21), deterministic execution allocations 6,672,499,861 B / 26,914,824 (flat), peak
  142,379,870, output `15be7c19…` identical, ratchet no regression.
- x86_64 quality (`9a750dd`): search 5,141/17/5 ms (interpreter / native / Rust), adler
  640/31/0, wordmix 1,471/2/1, listsum 85/0/0, elfread 2,646/33/1, merge 6,377/12/4; checksums
  unchanged; 9 of 10 kernel functions compile.
- Native coverage (`ed31c3c`): **1,395 of 1,467** functions compiled (95.09 %), **99.05 %** of
  exclusive time in compiled functions (07c42cdad: 99.26 %); 72 interpreted. Hybrid `--hybrid`
  compiles **1,430 of 1,467** functions with **228 boundary sites in 78 functions**, unchanged
  from 07c42cdad.

## Pin `release-752192c27` (#1963 XSH-730 closes on sharedmap u16, #1960 XSH-742 sysroot receipt closure, f5272d9c9 nested record mismatch labels)

`bd0e876` pinned `release-752192c2733f0380790147aa02eeaa6665a4dbb3` (19 assets: Linux x86_64 and
aarch64, aarch64-apple-darwin, paired portable release; published 05:24:18Z, Darwin assets added
08:14Z). Linux: xsh x86_64-linux-musl 32,190,056 `f240c2dd…`, aarch64-linux-musl 25,413,448
`12d86080…`; xsht x86_64-linux-musl 48,619,496 `870fdb0e…`, aarch64-linux-musl 36,498,248
`b82c8d6f…`. Darwin: xsh aarch64-apple-darwin 24,593,680 `9d09a682…`, xsht 34,770,384
`8d9c9d93…`. Locks: the aarch64 file was written in the 752192c27 lab
(`xld-lab:95713cab9d9abc95`, same tag both hosts) and the x86_64 digest lines written from the
release digests matched the rebuilt x86_64 lab (`tools.sh write` left the file unchanged;
`tools.sh check` passes).

The release covers since `41cbb6462`: `f5272d9c9` fix(check) that distinguishes nested record
mismatch labels, the XSH-730 and XSH-742 ticket closures (#1963, #1960) and test/check
qualification on the current frontend base — no runtime, native-lex or linker-visible change.
`release-1e835809b` (#1961 XSH-788 EPERM, #1965 darwin stubs, #1958 xinfer native-lex, #1968
XSH-722 tls_accept client certs) is the next newer cut, Linux-only at this pin.

Checks at the pin:

- `make check` with the 752192c27 Darwin pair: 970 passed, 0 failed, 0 skipped; purity 123
  modules clean; ledger 92 units consistent.
- aarch64 matrix clean: 395/395 · 36/36 · 36/36 · 46/46, ratchet no recorded pass lost. x86_64
  matrix clean: 433/433 · 36/36 · 36/36 · 54/54, ratchet no recorded pass lost.
- x86_64 perf re-recorded (`8132abc`, host load 11–36): round 1 at load 11 was 35,484 ms; the
  recorded round (3) was 42,973 ms / 3,331 phase CPU ticks at load 29 (`41cbb6462`: 32,020 ms /
  3,163 ticks at load 8–10), so the wall is load-inflated; deterministic execution allocations
  6,672,481,893 B / 26,914,897 (flat), peak 142,378,182, output `15be7c19…` identical, ratchet
  no regression.
- x86_64 quality (`1935bbb`): search 4,874/14/4 ms (interpreter / native / Rust), adler
  627/30/0, wordmix 1,379/2/1, listsum 93/0/0, elfread 2,726/28/1, merge 6,635/12/5; checksums
  unchanged; 9 of 10 kernel functions compile.
- Native coverage (`a79ce36`): **1,395 of 1,467** functions compiled (95.09 %), **99.27 %** of
  exclusive time in compiled functions (41cbb6462: 99.05 %); 72 interpreted. Hybrid `--hybrid`
  compiles **1,430 of 1,467** functions with **228 boundary sites in 78 functions**, unchanged.
- aarch64 runtime-fixture perf: the first two ratchet attempts ran under co-tenant load (host
  26–60) and measured 2,215 ticks against the 1,400 record (1.58×, over the 1.5× gate at that
  load; allocations and output identical); the retry at host load ~13–16 passed — wall
  16,813 ms / 1,573 ticks at in-VM load 1 (load-inflated; the `9dd90cb10f` record stands at
  15,000 ms / 1,400 ticks), allocations 7,068,611,213 B / 28,437,151, peak 150,062,182, output
  `be6a5ae5…` identical. The recorded row stays the M3 one (no quiet slot for a record).

### Full-product performance at the 752192c27 pin

The whole-XSH numbers under "Pin `release-9dd90cb10f` (M3…)" are from the M3 qualification,
two pins before `752192c27`. This section measures the two full-product quantities at XSH
`752192c2733f0380790147aa02eeaa6665a4dbb3` with xld `d18b97a` (ticket XLD-19): native
translation latency and the complete XSH runtime link.

`native-lex` is built from XSH `752192c27` in the pinned `xsh-test:3d56101fa395572f` image
(`cargo build --locked --profile verification --features native-lex --bin native-lex --target
<triple>`; rustc 1.102.0-nightly (5b7b37aef 2026-11-08), clang 23.1.5, mold 3.1.0), and
`native-lex package [--hybrid] src/main.xsh OUT` runs in the xld worktree at `d18b97a`; the
counts match the pin's recorded native coverage in every round. Wall/user/sys and peak RSS come
from `wait4`.

| translation (3 rounds) | target / host (load) | compiled | wall s (median, range) | user s (median) | sys s | peak RSS KB |
| --- | --- | --- | --- | --- | --- | --- |
| default | aarch64, sentry containers (host 25–42, VM 9–17) | 1,395 / 1,467 | 2.79 (2.71–2.91) | 2.18 (2.12–2.24) | 0.27–0.30 | 525,952–527,760 |
| `--hybrid` | aarch64, sentry containers (host 25–42, VM 9–17) | 1,430 / 1,467; 228 sites in 78 fns | 2.76 (2.70–2.76) | 2.17 (2.17–2.22) | 0.26–0.31 | 524,340–526,868 |
| default | x86_64, threadripper host (24–26) | 1,395 / 1,467 | 4.33 (3.96–6.78) | 3.96 (3.65–4.04) | 0.28–0.34 | 523,840–646,524 |
| `--hybrid` | x86_64, threadripper host (24–26) | 1,430 / 1,467; 228 sites in 78 fns | 3.87 (3.67–4.25) | 3.63 (3.41–3.93) | 0.22–0.30 | 529,872–643,912 |

A container-local copy of the xld sources (control for the bind-mount filesystem) measured
3.08 s wall / 2.50 s user / 522,288 KB for the aarch64 default mode. M3 at `9dd90cb10f` recorded
1.29 s wall / 1.07 s user default (1,280 of 1,467 compiled) and 1.53 / 1.36 s `--hybrid` (1,376 of
1,467, 65 boundary sites in 30 functions) at host load ~12, peak RSS 524–525 MB. The current
aarch64 figure is ~2.1–2.3× wall and ~2.0× user at a much higher host load (25–42), with peak
RSS flat; the compiled counts and boundary sites are the pin's recorded native coverage.

Complete XSH runtime link. Bundle built from scratch at XSH `752192c27`: the stock-musl `xsh`
product closure in `xsh-test:3d56101fa395572f` (`cargo build --locked --profile verification -Z
build-std=std -Z build-std-features=optimize_for_size --target <triple> -p xsh --no-default-features
--features "xsh/net xsh/ssh xsh/tools xsh/allocator-bun" --bin xsh`, dist rustflags and cflags,
ordinary ELF objects, no LTO), linked through a logging mold 3.1.0 shim whose final argv is
expanded to a flat object list. The xld candidate is the hybrid `native-program` generated at
the pin (`native-lex package --hybrid src/main.xsh`); mold 3.1.0 is the flat oracle. Both run
the same resolved argv by direct exec (single process), three alternating rounds, with
`XLD_TIMING` on for xld.

| target | bundle | xld hybrid output | mold `--no-fork` output | xld vs mold |
| --- | --- | --- | --- | --- |
| aarch64 | 3,571 objects, 101,283,496 B; provider `libc.a` 2,410,276 B `3c0a24fe…`, `libunwind.a` 140,644 B `81882832…`; 3,603 flat argv lines | 37,246,320 B `7f15326f6f07438c…` | 37,787,432 B `d0e9661538b3dc72…` | −541,112 B (−1.43 %) |
| x86_64 | 3,585 objects, 107,934,112 B; provider `libc.a` 2,403,614 B `d43d8385…`, `libunwind.a` 132,782 B `3ab7ab25…`; 3,620 flat argv lines | 42,766,656 B `d5c3513c1efcf5aa…` | 43,818,088 B `d1f81cdad366cf77…` | −1,051,432 B (−2.40 %) |

Build products and candidates: xsh `752192c27` aarch64 37,665,688 B `c17cb09e…`, x86_64
43,736,384 B `6f0cdcff…`; hybrid `native-program` aarch64 101,168,408 B `285d17d6…` (1,430 of
1,467 functions compiled, 228 boundary sites in 78 functions), x86_64 107,215,736 B `807a4111…`.
`verify.xsh` exits 0 on all four outputs; `compare.xsh` reports equivalent semantics on the
AArch64 pair (segments 10, sections 30, symbols 129,603, entry 4,141,472) and cannot judge
x86_64 (it is AArch64-only). Both aarch64 outputs run and report `xsh 0.0.1 (752192c2733f0380…)`.

| link (3 alternating rounds) | target / host load | wall s | user s | sys s | peak RSS KB | phase CPU ticks |
| --- | --- | --- | --- | --- | --- | --- |
| xld hybrid | aarch64, sentry container `--cpus 1` (container 0.7–2.6; host 1-min load 2.97 at start) | 9.41 / 9.20 / 10.09 | 8.65 / 8.56 / 9.06 | 0.34 / 0.32 / 0.41 | 640,244 / 638,948 / 643,440 | 879 / 868 / 930 |
| mold 3.1.0 `--no-fork` | same | 0.41 / 0.38 / 0.36 | 0.29 / 0.27 / 0.26 | 0.10 / 0.10 / 0.10 | 220,620 / 219,632 / 220,616 | — |
| xld hybrid | x86_64, threadripper host (17.5 → 30.7) | 23.85 / 20.34 / 23.90 | 18.37 / 18.91 / 15.93 | 1.09 / 0.56 / 0.77 | 663,676 / 665,432 / 654,920 | 1,912 / 1,913 / 1,636 |
| mold 3.1.0 `--no-fork` | same (25.2 / 30.0 / 30.7) | 1.30 / 1.03 / 1.18 | 0.74 / 0.70 / 0.58 | 5.18 / 4.64 / 1.68 | 222,624 / 224,592 / 224,292 | — |

The `enter` line holds 17 / 17 / 15 ticks of XSH preparation on aarch64 and 23 / 28 / 23 on
x86_64. Round 1 phase wall ms (CPU ticks in parentheses):

| phase | aarch64 | x86_64 |
| --- | --- | --- |
| load | 679 (36) | 951 (51) |
| select | 727 (73) | 1,948 (173) |
| prepass | 293 (28) | 971 (67) |
| gc | 1,166 (115) | 2,738 (253) |
| icf | 1,255 (126) | 3,522 (335) |
| merge | 395 (38) | 2,025 (68) |
| resolve | 1,030 (103) | 3,576 (231) |
| dynamic | 566 (55) | 3,314 (317) |
| resolve2 | 31 (3) | 105 (7) |
| layout | 1,372 (137) | 864 (83) |
| relocate | 1,115 (111) | 2,379 (213) |
| pack | 13 (1) | 58 (6) |
| emit | 435 (44) | 832 (81) |
| stamp | 27 (1) | 51 (4) |
| publish | 77 (8) | 188 (23) |
| total | 9,182 (879) | 23,523 (1,912) |

Comparison with the M3 aarch64 row (XSH `9dd90cb10f`): bundle 3,570 objects / 101,106,168 B
(here +1 object, +177,328 B); mold 37,735,000 B `2134b663…` (here +52,432 B); hybrid xld
37,190,880 B `a0052a84…` (here +55,440 B, xld-vs-mold delta −541,112 vs −544,120 B);
`verify.xsh` clean on both, `compare.xsh` equivalent (symbols 129,559 → 129,603, entry
4,139,248 → 4,141,472); peak RSS 639,824–642,140 KB (here 638,948–643,440 KB, flat). The wall and
CPU time are **~1.7–2.0× higher**: M3 recorded 5.27–5.37 s wall, 5.15–5.20 s user, 444 phase
CPU ticks at host load 3.5–5.5; this measurement is 9.20–10.09 s wall, 8.56–9.06 s user, 868–930
ticks at container load 0.7–2.6 (host 1-min load 2.97 at the start; two pre-hold repeats at host
load 34–44 measured 7.88–9.13 s wall and 7.44–8.48 s user, so the CPU difference is not a
load-window artifact). Loads, the XSH pin (two releases on: `07c42cdad`, `41cbb6462`,
`752192c27`) and the hybrid coverage differ: 752192c27 compiles 1,430 of 1,467 functions with
228 boundary sites in 78 functions against M3's 1,376 of 1,467 with 65 sites in 30 (#1944
recursive functions compiled turns recursive self-calls into interpreted boundaries), and the
native translation latency above is also ~2× M3 in both wall and user time at the same pin.
xld source between the M3 pin and `d18b97a` changed only `0b214bb` (layout instruction bias for
merged section offsets). M3's mold oracle row (0.20 s wall, 0.015 s user, 18.8 MB) was the fork
parent; the `--no-fork` mold rows here are the whole link. The x86_64 rows are a new baseline at
this pin: the earlier x86_64 w1 receipt (evaluation/buildlib/README.md, XSH `7b8199fdc7`,
3,446 objects / 105,725,648 B) recorded xld hybrid 13.2–14.5 s wall at load ~4–7 and mold
0.25–0.30 s, so revision, bundle and load differ.

## Pin `release-1e835809b` (#1958 xinfer native-lex, #1961 XSH-788 kill-group EPERM, #1965 darwin stubs, #1968 XSH-722 tls_accept client certs, #1975 XSH-734 prepared prep)

`2484a4a` pinned `release-1e835809b3b3e5f210675cd2072a8e37c226b259` (19 assets: Linux x86_64 and
aarch64, aarch64-apple-darwin, paired portable release; Linux published 08:04Z, Darwin added
09:59:37Z). Linux: xsh x86_64-linux-musl 32,190,056 `94270ab6…`, aarch64-linux-musl 25,413,448
`90e062e9…`; xsht x86_64-linux-musl 48,626,408 `c059e8ac…`, aarch64-linux-musl 36,502,600
`959690ab…`. Darwin: xsh aarch64-apple-darwin 24,626,448 `158519be…`, xsht 34,786,624
`ff911170…`. Locks: the aarch64 file was written in the 1e835809b lab
(`xld-lab:f8c58007aa7255ca`, same tag both hosts) and the x86_64 digest lines written from the
release digests matched the rebuilt x86_64 lab (`tools.sh write` left the file unchanged;
`tools.sh check` passes).

The release covers since `752192c27`: #1958 (xinfer native-lex), #1961 XSH-788 kill-group EPERM,
#1965 darwin stubs, #1968 XSH-722 TLS client certificates, #1975 XSH-734 prepared preparation,
and the #1964/#1962 docs. It is the newest complete 19-asset release; `24f205798` never got
Darwin assets (its dispatch was displaced by the newer `088cdca9a` run).

Checks at the pin:

- `make check` with the 1e835809b Darwin pair: 970 passed, 0 failed, 0 skipped; purity 123
  modules clean; ledger 92 units consistent.
- x86_64 matrix clean: 433/433 · 36/36 · 36/36 · 54/54, ratchet no recorded pass lost;
  aarch64 matrix clean: 395/395 · 36/36 · 36/36 · 46/46, ratchet no recorded pass lost.
- x86_64 perf re-recorded at host load 6.2–6.5 (`0ad9c36`): wall 35,562 ms / 3,397 phase CPU
  ticks (round 2; `752192c27`: 42,973 ms / 3,331 ticks at load 29; `41cbb6462`: 32,020 ms /
  3,163 ticks at load 8–10), deterministic execution allocations 6,672,493,228 B / 26,914,725
  (flat), peak 142,378,942, output `15be7c19…` identical, ratchet no regression.
- x86_64 quality (`24fb6ff`): search 4,359/13/4 ms (interpreter / native / Rust), adler
  564/30/0, wordmix 1,354/0/1, listsum 84/2/0, elfread 2,630/30/1, merge 6,278/11/5; checksums
  unchanged; 9 of 10 kernel functions compile.
- Native coverage (`ea5c83e`): **1,395 of 1,467** functions compiled (95.09 %), **99.13 %** of
  exclusive time in compiled functions (752192c27: 99.27 %); 72 interpreted. Hybrid `--hybrid`
  compiles **1,430 of 1,467** functions with **228 boundary sites in 78 functions**, unchanged.
- aarch64 runtime-fixture perf: ratchet passed at host load 15–22 (in-VM max 10) — wall
  22,406 ms / 2,019 ticks (load-inflated against the 1,400-tick `9dd90cb10f` record, inside the
  1.5× gate), allocations 7,069,146,613 B / 28,457,033, peak 150,062,070, output `be6a5ae5…`
  identical; no quiet slot for a record, so the recorded row stays the M3 one.

## Native code-quality ratchet

`conformance/quality.tsv` is the recorded baseline for the six Rust-parity kernels of
[`evaluation/native/quality`](../evaluation/native/quality/README.md) (`search`, `adler`, `wordmix`,
`listsum`, `elfread`, `merge`). Coverage says how much of the linker compiles natively; this ratchet
says how the compiled code compares with equivalent Rust on the same algorithms, inputs and
checksums, so a translator or runtime change that keeps coverage but slows the generated code fails
a gate instead of passing silently.

```
XSH_REPO=~/xsh QUALITY_IMAGE=xsh-test:latest QUALITY_TARGET=~/xsh-p1-target sh dev/quality.sh   # make quality
XSH_REPO=~/xsh QUALITY_IMAGE=xsh-test:latest QUALITY_TARGET=~/xsh-p1-target sh dev/quality.sh --record
```

`dev/quality.sh` builds `native-lex` and the generated `native-program` for `kernels.xsh` at
`XSH_REPO`'s `XSH_REF` (default `origin/master`), builds `parity.rs` with `rustc -O` for
`x86_64-unknown-linux-musl`, and runs three alternating rounds of interpreter, native-program and
Rust per kernel inside the pinned lab image (`dev/lab.sh`). `dev/quality-report.xsh` compares the
combined run with `conformance/quality.tsv`:

- **gated:** every engine exits 0 in every round; the printed checksum agrees across rounds and
  engines and with the baseline `value`; the workload count matches the baseline; native median
  user CPU is at most 1.6x the baseline plus 2 ms (the bound absorbs host-load differences —
  record the baseline in a quiet window, and read the interpreter column as the load signal);
- **reported:** interpreter and Rust medians, `interp/native` and `native/rust` ratios, and
  `native_vs_baseline` (the per-kernel native user-CPU change against the recorded baseline, so
  codegen improvements and regressions are visible per run).

`--record` (or `make quality-record`) rewrites the target's baseline rows and the raw kernel TSVs
under `evaluation/native/quality/results/`. The current x86_64 baseline is the run at the
`93c3c8301` pin (the first codegen lane, #1792; threadripper load 7.3-8.6) recorded in the README
there: native is 17-316x faster than the interpreter and 5-50x slower than Rust (word-mix ~5x,
merge 10x, search 15x, elfread 47x; the codegen lane took search from 26x and merge from 20x,
and the larger-count slopes A/B is 1.80x-2.72x).
