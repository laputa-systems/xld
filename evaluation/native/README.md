# Native execution feasibility for xld (experiment)

Bounded experiment under the principal's direction (request 685a1f8f): compile a few of xld's
hot kernels with XSH's native/AOT machinery, measure what fraction of xld's hot code it covers,
and measure native versus interpreted speed. Nothing here changes xld's product path or gates:
`native-lex` and `native-program` are experiment binaries behind the `native-lex` Cargo feature
of XSH, off by default.

## How it was built (threadripper, XSH master `35e375a97`)

1. `cargo build --locked --profile verification --features native-lex --bin native-lex --target x86_64-unknown-linux-musl`
   in the XSH checkout (worktree at `35e375a97`), shared target dir.
2. Coverage: `native-lex package src/main.xsh DIR` in a checkout of xld `c2e1b41`; it prepares the
   whole linker program exactly as `xsh src/main.xsh` does, translates every function it covers
   and prints `interpreted: NAME: construct` per refused function plus `compiled: N of M`.
3. Executable: `cargo build ... --bin native-program` with `XSH_NATIVE_PROGRAM=DIR`; the result
   embeds the prepared image and the translated functions in one static musl executable.
4. Measurement: `evaluation/native/bench.xsh` inside `xld-lab:5eb13f2578b6580a` (the runtime
   fixture: 1,217 objects, 35,138,392 B, x86_64) alternating interpreted and native rounds;
   `evaluation/native/kernel_harness.xsh` for the covered-kernel micro measurement.

## Coverage: `native-lex package src/main.xsh` at `35e375a97`

`compiled: 290 of 1407 functions` (20.6 % of functions; none of the top-25 hottest functions).

Top refusal constructs (of 1,117 refused functions, counts over all constructs named):

| construct | functions |
| --- | ---: |
| a parameter of `Bytes` | 181 |
| `ExprModuleCall` (a module-qualified call) | 145 |
| `StmtForRecord` | 131 |
| calls an uncovered function | 114 |
| a constant tag (enum construction) | 93 |
| pattern `ResultErr` / `ResultOk` | 78 / 77 |
| record spread | 77 |
| `ExprBytes` | 74 |
| method `word_and` on `Int` | 68 |
| `StmtMatch` | 66 |
| an error that is not a constructor | 65 |
| a pattern of a variant with fields | 48 |

Hot functions and their refusal (from `interpreted:` lines):
`apply.relocated` (match for null on anything but an optional; the error path), `merge.rewrite`
(a parameter of `Bytes`), `inflate.decode` (a parameter of `Bytes`, `StmtMatch`, `ResultOk`/`ResultErr`),
`amd64.encode` (module call, `ExprBytes`), `amd64.signed`/`unsigned` (patterns, module call),
`elf.names.decode` (`Bytes` parameter and module call), `apply.operand` (a condition with a pattern),
`arrange.admitted` (`word_and` on `Int`), `xxh3.mix16`/`accumulate_512` (`Bytes` parameter),
`layout.names.output_name` (calls an uncovered function).

Compiled functions that are hot (50 of 342 pure/proc sites with >= 1,000 calls): the leaf helpers
`merge.locate` (67,848 calls, 0.35 s), `tombstone.value`, `version.names.base`,
`versioning.has_suffix`, `apply.ordered_by_offset`, `gc.record_at`, `placement.discarded`,
`initfini.legacy_name`, `comdat.ignored_section`, `amd64.width`, `apply.field_width`,
`apply.call_through_plt`, `select.rank_of`, `boundaries.is_identifier`, `symbols.visibility_rank`
and similar small pure functions.

## Covered-kernel speed: `kernel_harness.xsh`

A binary search over a 256-entry `List[Int]`, the shape of `merge.locate`, called 1,000,000 times
in a `while` loop (`bench(count)` and `locate` both compile; `main` is refused for `StmtPrint`):
`compiled: 2 of 3 functions`. Interpreted with the local `xsh` at `f23d8dd33`, native as a
`native-program` executable built at `35e375a97`, three alternating rounds on threadripper:

| engine | wall ms (rounds) | median | output |
| --- | --- | ---: | --- |
| interpreted | 4,840 / 4,846 / 4,952 | 4,846 ms | `127497688` |
| native | 114 / 114 / 109 | 114 ms | `127497688` |

Native is 42.5x faster on a covered scalar kernel with identical output, even including the
native executable's ~3 ms full image verification at start.

## Whole-linker fixture: native-program (290 functions) vs interpreter

Same runtime fixture inside `xld-lab:5eb13f2578b6580a` on threadripper, 2 alternating rounds,
load 6-11; interpreter is the `35e375a97` dist `xsh` (same revision as the native build) running
`src/main.xsh` of xld `c2e1b41` with `XSH_PREPARED_CACHE=off`; native is the `native-program`
executable built at `35e375a97` from the package above:

| engine | wall ms (rounds) | user ms | output |
| --- | --- | --- | --- |
| interpreter | 36,286 / 35,842 | 35,953 / 35,514 | `e710c9c1…`, 6,393,936 B |
| native (290 of 1407 functions) | 37,116 / 35,371 | 35,396 / 35,143 | `e710c9c1…`, 6,393,936 B |

Identical output and byte-identical SHA-256; wall time unchanged within run-to-run noise
(user time −0.6%). The 290 covered functions carry almost none of the link's time: the hot
kernels are all refused (see above). The kernel micro-measurement shows what the covered shape
gains once it compiles (42.5×), so the lever is coverage: `Bytes` parameters, module-qualified
calls, `for` over records, enum tags/constants, `Result` patterns, record spread and `ExprBytes`
account for most of the 1,117 refusals.

## Profile-weighted native coverage (the canonical measure)

Raw function coverage misleads: at xld `4d893e8` (pin `68e80f1e6`, translator `35e375a97`) the
translator compiles 334 of 1,459 functions (22.9%), but `xsht profile --json` of the unchanged
linker on the x86_64 runtime fixture puts only **5.40%** of exclusive CPU time (3.37 s of 62.5 s)
in compiled functions; 0 of the top 17 hotspots compile (`merge.locate`, 18th, and
`object.symbol_place_tag`, 25th, are the only compiled ones in the top 25).

`evaluation/native/coverage.xsh` computes this from three files: the profile JSON, the compiled
names from `native-lex package` (`grep -o 'name: "..."' compiled.rs | sed 's|.*/||'`), and its
`interpreted:` lines. `sh dev/native-coverage.sh pins` checks and prints the recorded summary
(`evaluation/native/coverage.tsv`); `measure` and `record` regenerate it.

Recorded ranking by exclusive time of the refused top-30 hotspots (ns, share):

| construct | exclusive s | share of total | hotspots |
| --- | ---: | ---: | ---: |
| a parameter of `Bytes` | 27.27 | 43.6% | 14 |
| `ExprModuleCall` | 17.77 | 28.4% | 8 |
| a comprehension over a pattern | 14.87 | 23.7% | 5 |
| `ExprBytes` | 7.98 | 12.7% | 4 |
| `ExprPipeline` | 6.18 | 9.8% | 3 |
| `StmtMatch` | 5.74 | 9.1% | 2 |
| `word_and` on `Int` | 5.35 | 8.5% | 4 |
| `StmtForRecord` | 5.29 | 8.4% | 6 |
| `ExprSlice` / `ResultOk` / `ResultErr` | 4.41 | 7.0% | 1 |
| a condition with a pattern | 3.21 | 5.1% | 4 |
| `ExprTag` / record spread | 1.38 | 2.2% | 1 |
| `word_xor` on `Int` | 0.88 | 1.4% | 1 |
| an error that is not a constructor | 0.70 | 1.1% | 1 |

Greedy admission order (admit the construct that completes the most exclusive time among the
functions whose only remaining blocker it is; cumulative share of total exclusive time):

| step | construct | unlocked s | functions | cumulative |
| ---: | --- | ---: | ---: | ---: |
| 1 | a parameter of `Bytes` | 13.61 | 31 | 27.1% |
| 2 | `ExprModuleCall` | 7.94 | 16 | 39.8% |
| 3 | `word_and` on `Int` | 6.01 | 37 | 49.5% |
| 4 | a comprehension over a pattern | 3.51 | 9 | 55.1% |
| 5 | `StmtForRecord` | 3.23 | 29 | 60.3% |
| 6 | `ExprBytes` | 2.53 | 17 | 64.3% |
| 7 | a condition with a pattern | 1.30 | 9 | 66.4% |
| 8 | an error that is not a constructor | 1.21 | 17 | 68.3% |

The heavy functions need combinations: `apply.relocated` (4.83 s) needs `ExprBytes`,
`ExprModuleCall`, `ExprPipeline` and `StmtMatch`; `inflate.zlib` (4.41 s) needs `ExprModuleCall`,
`ExprSlice`, a comprehension and `Bytes`; `inflate.take` (3.86 s), `read_relocation_columns`
(1.71 s), `elf.fields.u64`/`u32` and `xxh3.u64_at` need `Bytes` plus `ExprModuleCall`;
`object.parse` (1.58 s) needs `ExprBytes`, `StmtForRecord`, a comprehension and `Bytes`.

Exclusive times are interpreter time: the interpreter-to-native boundary overhead is not yet in
this share, and the covered-kernel measurement (42.5x native on `kernel_harness.xsh`) shows the
per-call gain once a function compiles. Each admission tranche is measured end to end by
rebuilding `native-program` for the unchanged linker and running the fixture.

## Admission tranches measured on the unchanged linker (xld `4d893e8`, pin `68e80f1e6`, x86_64 fixture)

XSH admitted word operations (`525e06c30`, #1739), `Bytes` parameters and operations
(`5e10db437`, #1743), and error-family values (#1745). For each translator commit
`native-lex package src/main.xsh` and `native-program` were rebuilt on threadripper and the
unchanged linker's fixture was run through `evaluation/native/bench.xsh` (2 alternating
rounds, same interpreter, threadripper load noted — shared host, so wall/user are noisy; RSS
and output identity are exact):

| translator | compiled functions | profile-weighted exclusive | interpreter wall / user | native wall / user | max RSS |
| --- | ---: | ---: | --- | --- | --- |
| `35e375a97` | 334 (22.9%) | 5.40% | 36.3 / 35.8 s (quiet) | 37.1 / 35.4 s | 412-428 MB |
| `525e06c30` word ops | 435 (29.8%) | — | 52.2-60.2 / 51.7-59.2 s (load 36-45) | 51.8-55.8 / 51.4-55.4 s | 444 → 297 MB |
| `5e10db437` + `Bytes` | 495 (33.9%) | 42.87% | 41.5-47.4 / 41.0-46.9 s (load 22-30) | 36.3-38.3 / 33.7-36.1 s | 452 → 305 MB |
| `5ee713296` + error values, discard comprehensions (#1745/#1746) | 584 (40.0%) | 51.00% | 47.6-61.6 / 47.2-61.0 s (load 25-29) | 27.7-31.4 / 27.5-31.1 s | 451 → 309 MB |
| `effda7ae5` + bytes module calls, record-target loops (#1747/#1748/#1751) | 609 (41.7%) | 51.00% | 55.0-60.5 / 54.2-59.4 s (load 27-30) | 41.3-41.9 / 40.5-41.0 s | 450 → 298 MB |
| `e4f2d003e` + constant tags, record spread (#1750/#1752) | 669 (45.9%) | 51.30% | 63.6-64.2 / 63.0-63.5 s (load 34-35) | 36.7-38.2 / 36.3-37.7 s | 448 → 301 MB |
| `e4e66fde7` + Result patterns, `StmtMatch`, if-let, bytes slice (#1753/#1754) | 788 (54.0%) | 54.42% | 49.5-56.2 / 49.0-55.6 s (load 24-30); quiet re-run 44.7-48.2 / 44.2-47.8 s (load 16-20) | 28.6-35.7 / 28.2-34.5 s; quiet 25.9-25.2 / 25.6-25.0 s | 433 → 304 MB |
| `eb3317c86` + slice expressions, dense `List` constants (#1756) | 827 (56.7%) | 54.93% | — (`native-program` build fails, below) | — | — |
| `899eaf93c` + enum variants with fields (#1755) | 851 (58.3%) | 55.16% | — (`native-program` build fails, below) | — | — |
| `6ec6ad9ec` + #1759 slice/variant borrow fixes | 851 (58.3%) | 55.16% | 42.0-43.5 / 41.7-43.1 s (load 12-17) | 23.7-23.9 / 23.5-23.6 s | 452 → 305 MB |
| `ce60656a1` + #1758 native methods (`get` as Result, `starts_with`, `find`) | 908 (62.2%) | 55.71% | — (`native-program` build fails, below) | — | — |
| `780e3c1c1` + #1760 compound list stores | 916 (62.8%) | 67.16% | — (`native-program` build fails, below) | — | — |
| `7444b2c97` + #1761 Str-map stores, #1762 argument binding | 973 (66.7%) | 68.10% | 50.8-55.1 / 50.2-54.5 s (load 23-30) | 20.3-24.0 / 19.9-23.7 s | 448 → 300 MB |
| `c24530c4f` + #1763 `Bytes.utf8`, `decode_lossy`, narrowed null matches | 998 (68.4%) | 68.90%* | 61.2-62.1 / 60.6-61.3 s (load 34-40) | 24.9-25.1 / 24.6-24.6 s | 451 → 298 MB |
| `9ea4cafc2` + #1765 docs only (same set) | 998 (68.4%) | 68.90%* | 62.4-70.9 / 61.9-70.1 s (load 28-64) | 21.3-18.9 / 18.1-18.7 s | 450 → 307 MB |
| `7194e40aa` + #1766 str methods, map keys, bytes compare | 1024 (70.2%) | 69.86%* | 48.5-50.3 / 47.7-49.9 s (load 21-23) | 17.7-19.1 / 17.4-18.9 s | 450 → 305 MB |
| `54171c8ed` + #1767 list pipelines (`where`, `sort-by`, `sort`) | 1058 (72.5%) | 72.00%* | 55.4-55.4 / 54.7-54.7 s (load 30-34) | 22.5-21.9 / 22.1-21.5 s | 450 → 305 MB |
| `bba44ad08` + #1770 enum payload patterns (`Tag`/`TagTest` fields bound, literals tested) | 1113 (76.3%) | 74.37%* | 55.1-61.2 / 53.4-60.6 s (load 24-33) | 20.6-18.3 / 20.2-18.0 s | 418 → 300 MB |
| `3cc534701` + #1772 crypto, #1773 error patterns (`ErrorTest`/`ResultTest`, error field reads) | 1117 (76.6%) | 74.42%* | 49.5-49.9 / 49.0-49.5 s (load 19-22) | 16.5-16.0 / 16.2-15.9 s | 447 → 299 MB |
| `506665d2e` + #1774 chunked store path | 1130 (77.5%) | 74.96%* | 46.6-51.9 / 46.1-51.4 s (load 19-24) | 15.4-15.3 / 14.9-15.0 s | 421 → 307 MB |
| `1c99bf397` + #1781 `ExprStrMatch`/`StmtStrMatch`, #1764/#1780 merges | 1140 (78.1%) | 74.96%* | 35.9-30.7 / 35.6-30.4 s (load 5.7-10.7) | 10.9-10.1 / 10.8-10.0 s | 452 → 306 MB |
| `3b3987944` + #1775 `StmtLoop`, #1782 docs | 1168 (80.1%) | 77.13%* | 41.2-41.2 / 40.9-41.0 s (load 12-14) | 12.4-12.4 / 12.3-12.2 s | 452 → 306 MB |
| `9b3c10150` + #1776 list concat and owned-list patterns | 1220 (83.6%) | 83.00%* | 36.9-40.7 / 36.6-40.4 s (load 9.9-10.4) | 9.5-9.7 / 9.4-9.6 s | 454 → 300 MB |

Output SHA `e710c9c1…` identical in every native run; exit 0. At 495 functions the native
build is about 16% faster in wall and 21% lower in user CPU on the loaded host, and its peak
RSS is 33% lower (native frames do not allocate). The `35e375a97` row with ~0 change confirms
the effect is the compiled set, not the executable itself. At 584 functions the native wall
median is 29.6 s against 54.6 s interpreted (-46%), user 29.3 s against 54.1 s (-46%), RSS 307
against 436 MB (-30%), under load 22-29 on both sides (interpreter 47.6/61.6 s, native
27.7/31.4 s). 15 of the top 25 hotspots now compile; the ten that do not are
`apply.relocated` (4.83 s), `inflate.zlib` (4.41), `inflate.build` (2.67), `object.parse`
(1.58), `merge.rewrite` (1.38), `select.select_with_roots` (0.91), `arrange.address_of`
(0.70, calls uncovered `edges`), `amd64.encode` (0.67, calls uncovered `signed`),
`object.read_symbol_columns` (0.65, a match for null on anything but an optional) and
`gc.collect` (0.52, `StmtForRecord` + a condition with a pattern). Remaining constructs by
exclusive time of the refused hotspots: `ExprModuleCall` 9.24 s, `ExprPipeline` 6.18,
`StmtMatch` 5.74, `StmtForRecord` 5.29, `ExprSlice` / `ResultOk` / `ResultErr` 4.41, a
condition with a pattern 3.21.

The profile-weighted jump from 5.40% (334) to 42.87% (495) is mostly `inflate.decode`
(9.15 s exclusive, 14.6% of total, the largest hotspot) plus the `words.*` helpers and the
`Bytes`-parameter leaves (`xxh3.*`, `fields.u64`/`u32`, `adler32.compute`,
`read_relocation_columns`). Next blockers by exclusive time at the 495 set: error value not a
constructor (+5.64 s, 29 functions), comprehension over a pattern (+3.51 s, 9), `StmtForRecord`
(+4.46 s, 31), a condition with a pattern (+1.30 s, 9), record spread (+0.76 s, 23); then the
combination blockers `apply.relocated` (4.83 s; `ExprPipeline`, comprehension,
`ExprModuleCall`, `StmtMatch`), `inflate.zlib` (4.41 s), `inflate.build` (2.67 s),
`object.parse` (1.58 s).

Note: the merge commit `70eae808a` (both #1743 and #1738) had `Ty::Bytes` back in the
parameter refusal line, so a build at exactly `70eae808a` compiles 443 of 1,459 (the Bytes
admission was lost in the merge); reported to the XSH captain and fixed in #1746.

After #1747 (`bytes.zero`/`from_ints`/`from_text`/`concat`/`with_bytes`, merged in `885fe93aa`)
and #1748 (record-target `for` loops, merged in `5f0d918f4`), `native-lex package src/main.xsh`
at `5f0d918f4` compiles 609 of 1,459 functions (41.74%), but the profile-weighted exclusive
time stays at **51.00%** (31.86 s of 62.47 s) — the same as at 584: the 25 newly compiled
functions (thunks, ehframe, shared helpers) are outside the top-30 hotspots. The
`native-program` build from that `compiled.rs` failed with five rustc E0502 errors (borrow of
`rt` in an inline argument block of `rt.bytes_from_ints` / `rt.bytes_concat`, e.g. `words.xsh`
`word` and `tls.xsh` `arm64_instruction`), reported to the XSH captain and fixed in #1751
(`effda7ae5`, which binds computed arguments before the `rt` call). At `effda7ae5` the
`native-program` builds and runs (2 alternating rounds, same interpreter, threadripper
load 27-30 on both sides): interpreter wall 55.0 / 60.5 s, user 54.2 / 59.4 s, RSS 449.9 /
450.3 MB; native wall 41.3 / 41.9 s, user 40.5 / 41.0 s, RSS 294.3 / 300.9 MB — wall median
−28%, user −28%, RSS −34% (the 584-function run measured −46% at lower load, so the ratio
moves with host contention; RSS and output identity do not). Output SHA `e710c9c1…` identical,
exit 0. Boundary counters: `calls=2009305 ns=961364551` and `calls=2009305 ns=968823446`,
about 480 ns per crossing including the native body, 0.96 s total (~1.7% of interpreter wall).

At `e4f2d003e` (#1752 record spread on top of #1750 constant tags, which together took the
package from 609 to 669 of 1,459 = 45.85%) the profile-weighted exclusive time is **51.30%**
(32.05 s of 62.47 s) — record spread mostly unblocked `object.parse` (its only remaining
blocker is `starts_with` on `Bytes`) and `gc.collect`, while `inflate.zlib` (4.41 s) still
needs `constant List` / `ExprSlice` / `ResultOk` / `ResultErr`, `apply.relocated` (4.83 s)
needs non-enumerate pipeline stages and `StmtMatch`, `inflate.build` (2.67 s) a checked or
compound store, and `merge.rewrite` (1.38 s) a condition with a pattern. Bench (2 alternating
rounds, same interpreter, load 34-35 on both sides): interpreter wall 64,154 / 63,635 ms, user
63,460 / 62,993 ms, RSS 448.5 / 447.7 MB; native wall 36,659 / 38,188 ms, user 36,259 /
37,686 ms, RSS 303.6 / 298.7 MB — wall median −42%, user −42%, RSS −33%. Output SHA
`e710c9c1…` identical, exit 0. Boundary: `calls=2041877 ns=809881642` and
`calls=2041877 ns=891521994`, about 400-437 ns per crossing including the native body,
0.81-0.89 s total (~1.3% of interpreter wall).

At `e4e66fde7` (#1753 Result patterns / `StmtMatch` / `if let` and #1754 bytes slice) the
package compiles 788 of 1,459 (54.0%) and profile-weighted exclusive time reaches **54.42%**
(34.0 s of 62.47 s). The `Result` patterns, `StmtMatch` and if-let chains of `apply.relocated`,
`inflate.zlib` and `select_with_roots` are admitted; what remains refused in the top-25 is
`apply.relocated` (a pipeline whose stages are not enumerate, pattern `ErrorTest`),
`inflate.zlib` (constant `List`, `ExprSlice`), `inflate.build` (a checked or compound store),
`object.parse` (`starts_with` with 1 arguments on `Bytes`), `merge.rewrite` (method `get`,
`ExprTag`), `select_with_roots` (a pipeline whose stages are not enumerate),
`arrange.address_of` (uncovered `arrange.edges`), `read_symbol_columns` (a match for null on
anything but an optional), `gc.collect` (a store under a key that is not `Int`),
`got.collect` (membership of `Str` in `Map(Str, Int)`), `arrange.gather` (a pipeline whose
stages are not enumerate) and `symbols.definition` (method `get`); `amd64.encode` (0.67 s) now
compiles.
Bench at 788 (2 alternating rounds, same interpreter): interpreter wall 49.5 / 56.2 s, user
49.0 / 55.6 s, RSS 419.7 / 447.1 MB (load 24.0 / 29.5); native wall 28.6 / 35.7 s, user 28.2 /
34.5 s, RSS 304.2 / 303.3 MB (load 24.7 / 32.4) — wall median −39%, user −40%, RSS −30%;
output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=2426377 ns=754315929` and
`ns=997790249`, 311-411 ns per crossing including the native body, 0.75-1.00 s (~1.5-1.8% of
interpreter wall). A re-run at `3431b7317` (= `e4e66fde7` plus an unrelated workload-report
change; same 788 functions) under half the load (15.6-20.2) gave a cleaner ratio: interpreter
wall 44.7 / 48.2 s, user 44.2 / 47.8 s, RSS 419.6 / 422.4 MB; native wall 25.9 / 25.2 s, user
25.6 / 25.0 s, RSS 302.9 / 306.4 MB — wall median −45%, user −45%, RSS −28%; boundary
`calls=2426377 ns=661480196` and `ns=661561738`, 273 ns per crossing, 0.66 s (~1.4% of
interpreter wall).


At `eb3317c86` (#1756 slice expressions and dense `List` constants) the package compiles 827 of
1,459 functions (56.68%) and profile-weighted exclusive time reaches **54.93%** (34.32 s of
62.47 s). `inflate.zlib`'s own blockers (`constant List`, `ExprSlice`) are cleared; its only
remaining blocker is now `a call to inflate.build, which is not covered`, and `inflate.build`
is refused for `a checked or compound store`, so zlib's 4.41 s waits on the store in
`build` (2.67 s). Remaining top-25 refused: `apply.relocated` 4.83 (pipeline-not-enumerate,
pattern `ErrorTest`), `inflate.zlib` 4.41, `inflate.build` 2.67, `object.parse` 1.58
(`starts_with` on `Bytes`), `merge.rewrite` 1.38 (method `get`, `ExprTag`), `select_with_roots`
0.91 (pipeline-not-enumerate), `arrange.address_of` 0.70 (uncovered `edges`), `gc.collect`
0.52 (store under key not `Int`), `got.collect` 0.45 (`Str` in `Map` membership),
`arrange.gather` 0.44, `symbols.definition` 0.40 (method `get`). The `native-program` build
fails at `eb3317c86` with four rustc E0716 errors ("temporary value dropped while borrowed")
in the new slice-expression translation: `let bytes = (rt.slice_value(...)?).borrow(); for
byte in bytes.bytes()` (functions `newlines`, `number`, `looks_printable`, `printable`), so
not yet measured; reported to the XSH captain. No wall/RSS number for 827.


At `899eaf93c` (#1755 enum variants with fields on top of #1756) the package compiles 851 of
1,459 (58.32%) and profile-weighted exclusive time is **55.16%** (34.46 s of 62.47 s);
`merge.rewrite`'s `ExprTag` is cleared and its only blocker is `method get` (1.38 s). The
`native-program` build now fails with ten errors in two families: the four slice-borrow
E0716s above, and six E0502 borrow errors from #1755's variant construction with fields —
`rt.tag(path, name, vec![<field expression calling rt / a compiled helper>])` (for example
`rt.tag("...BuildId", "Hex", vec![match { let a0 = s0; let prior = rt.enter_call(28, ...);
let result = xsh_28_build_id_bytes(rt, image, a0); rt.leave_call(prior); result }? ...])`),
the same shape as the #1751 bytes-call borrow. Both reported to the XSH captain and fixed in
#1759 (`6ec6ad9ec`: bytes loop heads bind the value before `.borrow()`, variant fields are
bound to locals before `rt.tag`). At `6ec6ad9ec` the `native-program` builds clean and runs
(851 functions, 2 alternating rounds, same interpreter, threadripper load 12-17): interpreter
wall 43,478 / 42,046 ms, user 43,144 / 41,728 ms, RSS 452.4 / 422.1 MB; native wall 23,922 /
23,650 ms, user 23,584 / 23,461 ms, RSS 305.3 / 303.7 MB — wall median −44%, user −44%,
RSS −33%. Output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=2458839
ns=659715366` and `ns=667958083`, 268-272 ns per crossing including the native body, 0.66 s
(~1.5% of interpreter wall).


At `ce60656a1` (#1758: `Bytes` `starts_with`/`ends_with`/`find`/`hex`, `Str` `find(start)`/
`replace`, `List`/`Map` `get` as `Result`) the package compiles 908 of 1,459 functions
(62.23%) but profile-weighted exclusive time only reaches **55.71%** (34.80 s of 62.47 s):
the newly compiled functions are small callers, and the heaviest refused hotspots moved to
"a call to an uncovered function" — 8.07 s across four hotspots: `object.parse` (1.58 s) now
calls `object.text_at` → `names.decode`, refused for `method utf8 with 0 arguments on Bytes`;
`merge.rewrite` (1.38 s) calls `contracts/object.update_symbols` → `place_parts`, refused for
`a pattern of a variant with fields, pattern TagTest`. Unchanged: `apply.relocated` 4.83
(pipeline-not-enumerate, pattern `ErrorTest`), `inflate.zlib` 4.41 (calls uncovered
`inflate.build`), `inflate.build` 2.67 (checked/compound store), `select_with_roots` 0.91
(pipeline-not-enumerate), `arrange.address_of` 0.70 (uncovered `edges`), `gc.collect` 0.52
(store under a key that is not `Int`), `got.collect` 0.45 (`Str` in `Map` membership),
`arrange.gather` 0.44, `symbols.definition` 0.40 (`Str` in `Map` membership). The
`native-program` build fails at `ce60656a1` with three E0502 errors from the new `Map get as
Result` translation: `rt.text_map_get(image.shape57.field(...)?, ({ let a0 = s7.borrow();
... enter_call(429, ...) xsh_429_symbol_key_at(rt, ...) ... }?).borrow().text())` in
`section_of` — the key argument calls `rt`/a compiled function while `rt.text_map_get` borrows
`rt`; reported to the XSH captain. No wall/RSS number for 908.


At `780e3c1c1` (#1760 compound list stores) the package compiles 916 of 1,459 (62.78%) and the
profile-weighted exclusive time jumps to **67.16%** (41.95 s of 62.47 s): `inflate.build` and
`inflate.zlib` now compile (with `decode` and `take`, the whole inflate path is native). What
is left in the top-25: `apply.relocated` 4.83 (pipeline-not-enumerate, pattern `ErrorTest`),
`object.parse` 1.58 (calls uncovered `text_at`, itself refused for `method utf8 with 0
arguments on Bytes` via `names.decode`), `merge.rewrite` 1.38 (calls uncovered `update_symbols`,
refused for `a pattern of a variant with fields, pattern TagTest` via `place_parts`),
`select_with_roots` 0.91 and `arrange.gather` 0.44 (pipeline-not-enumerate),
`arrange.address_of` 0.70 (uncovered `edges`), `read_symbol_columns` 0.65 (a match for null on
anything but an optional), `gc.collect` 0.52 / `got.collect` 0.45 / `symbols.definition` 0.40
(`Str` in `Map` membership). The `native-program` still fails at `780e3c1c1` with the three
`rt.text_map_get` E0502s (fixed by the XSH captain's #1762, not yet in that commit); no
wall/RSS number for 916.

At `7444b2c97` (#1761 Str-keyed map stores and membership, #1762 argument binding for the new
`rt` helpers) the package compiles 973 of 1,459 (66.68%) and profile-weighted exclusive time
is **68.10%** (42.54 s of 62.47 s); the `native-program` builds clean and runs. Bench (2
alternating rounds, same interpreter, threadripper load 23-30): interpreter wall 50,751 /
55,054 ms, user 50,201 / 54,514 ms, RSS 447.1 / 449.6 MB; native wall 20,285 / 23,969 ms,
user 19,896 / 23,716 ms, RSS 297.3 / 303.6 MB — wall median −58% (2.3x), user −59%,
RSS −33%. Output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=1800593
ns=927540424` and `ns=1186351217` — fewer crossings than at 851 (1.80 M against 2.46 M,
more work is inside compiled functions now), 515-659 ns per crossing including the native
body, 0.93-1.19 s (~2% of interpreter wall). Remaining top-25 refused hotspots are unchanged
from 916: `apply.relocated` 4.83, `object.parse` 1.58 (`text_at` → `names.decode`), `merge.rewrite`
1.38 (`update_symbols` → `place_parts`), `select_with_roots` 0.91, `arrange.address_of` 0.70
(`edges`), `read_symbol_columns` 0.65, `arrange.gather` 0.44.


At `c24530c4f` (#1763 `Bytes.utf8`, `decode_lossy`, narrowed null matches) the package compiles
998 of 1,459 (68.40%). The baseline profile `prof-68e-main.json` was lost when the host
restart deleted the checkout (`.work/tmp` scratch), so it was regenerated on threadripper
from the unchanged linker (`src/main.xsh` at `1dcd4b6` = same source as `4d893e8`) in the
`68e80f1e6` lab image, load 13.9; its total exclusive time is 48.39 s rather than the loaded
run's 62.47 s, so the weighted share is marked with an asterisk in the table and earlier
seconds are not directly comparable. Against the regenerated profile the weighted exclusive
is **68.90%** (33.34 s of 48.39 s). `native-program` builds clean and runs (2 alternating
rounds, same interpreter, threadripper load 30-40): interpreter wall 62,060 / 61,239 ms, user
61,339 / 60,593 ms, RSS 451.1 / 450.3 MB; native wall 25,084 / 24,933 ms, user 24,566 /
24,634 ms, RSS 294.1 / 301.5 MB — wall median −59%, user −59%, RSS −33%; output SHA
`e710c9c1…` identical, exit 0. Boundary: `calls=1868641 ns=1416671010` and `ns=1394037130`,
750-760 ns per crossing including the native body, 1.39-1.42 s (~2.3% of interpreter wall).
Remaining refused top-25 hotspots: `apply.relocated` 4.41 s (pipeline whose stages are not
enumerate, pattern `ErrorTest`), `merge.rewrite` 1.01 s (calls uncovered `update_symbols` →
`place_parts`: pattern of a variant with fields, `TagTest`), `object.parse` 1.01 s (calls
uncovered `read_group`), `arrange.address_of` 0.63 s (calls uncovered `edges` →
pipeline-not-enumerate), `select_with_roots` 0.49 s and `arrange.gather` 0.36 s
(pipeline-not-enumerate), `gc.collect` 0.43 s (an owned `List(Record(...))`), `symbols.definition`
0.37 s (calls uncovered `demangle.shown`), `merge.collect` 0.37 s (a store through a path).


At `7194e40aa` (#1766: `Str` `upper`/`trim`/`trim_end`/`translate`/`fields`/`parse_int_decimal`/
`repeat`, `Bytes` `repeat`/`compare`, `Map.keys`) the package compiles 1,024 of 1,459
functions (70.18%) and the profile-weighted exclusive time is **69.86%** (33.81 s of 48.39 s
against the regenerated baseline profile). Bench (2 alternating rounds, same interpreter,
threadripper load 21-23): interpreter wall 48,451 / 50,327 ms, user 47,670 / 49,878 ms, RSS
450.0 / 450.8 MB; native wall 17,710 / 19,109 ms, user 17,437 / 18,884 ms, RSS 306.2 / 304.7
MB — wall median −62% (2.6x), user −62%, RSS −32%; output SHA `e710c9c1…` identical, exit 0.
Boundary: `calls=1852534 ns=971550947` and `ns=1035616853`, 525-559 ns per crossing including
the native body, 0.97-1.04 s (~2% of interpreter wall). The refused top-25 hotspots are
unchanged from 998 (`apply.relocated` 4.41 s, `merge.rewrite` 1.01, `object.parse` 1.01,
`arrange.address_of` 0.63, `select_with_roots` 0.49, `gc.collect` 0.43, `symbols.definition`
0.37, `merge.collect` 0.37, `arrange.gather` 0.36).


At `54171c8ed` (#1767 list pipelines: `where`, `sort-by` with field or closure and optional
`desc`, `sort`, chains) the package compiles 1,058 of 1,459 functions (72.51%) and the
profile-weighted exclusive time is **72.00%** (34.84 s of 48.39 s). `select_with_roots`,
`arrange.gather` and `arrange.address_of`'s pipeline compile; `apply.relocated`'s only
remaining blocker is now `pattern ErrorTest` (its 4.41 s is still interpreted). Remaining
refused top-25: `apply.relocated` 4.41 s (pattern `ErrorTest`), `merge.rewrite` 1.01 s
(`update_symbols` → `place_parts`: pattern of a variant with fields, `TagTest`),
`object.parse` 1.01 s (`read_group`), `gc.collect` 0.43 s (`List(Record)`),
`symbols.definition` 0.37 s (`demangle.shown`), `merge.collect` 0.37 s (store through a path).
Bench (2 alternating rounds, same interpreter, threadripper load 30-36): interpreter wall
55,359 / 55,367 ms, user 54,715 / 54,665 ms, RSS 450.4 / 448.7 MB; native wall 22,502 /
21,884 ms, user 22,128 / 21,492 ms, RSS 305.4 / 305.3 MB — wall median −60% (2.5x), user −60%,
RSS −32%; output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=1868737
ns=1250207500` and `ns=1322654562`, 669-708 ns per crossing including the native body,
1.25-1.32 s (~2.3% of interpreter wall).


At `bba44ad08` (#1770 enum payload patterns: `Tag`/`TagTest` fields bound and literals tested) the
package compiles 1,113 of 1,459 functions (76.28%) and profile-weighted exclusive time is
**74.37%** (35.99 s of 48.39 s). The pattern refusals are gone; what is refused in the top-25
now: `apply.relocated` 4.41 s (pattern `ErrorTest`, being fixed by #1773), `merge.rewrite` 1.01 s
(calls uncovered `concat_symbols`, refused for an owned `List(Int)`), `object.parse` 1.01 s
(calls uncovered `read_crel` → `crel_uleb`, refused for `StmtLoop`), `select_with_roots` 0.49 s
(an owned `List(Int)`), `gc.collect` 0.43 s (an owned `List(Record([("object", Int),
("section", Int)]))`), `symbols.definition` 0.37 s (calls uncovered `demangle.shown`),
`merge.collect` 0.37 s and `arrange.gather` 0.36 s (a store through a path). Bench (2
alternating rounds, same interpreter, threadripper load 24-33 on both sides): interpreter wall
55,112 / 61,217 ms, user 53,420 / 60,620 ms, RSS 418.4 / 451.0 MB; native wall 20,601 / 18,277
ms, user 20,188 / 17,976 ms, RSS 300.1 / 303.4 MB — wall median −65% (2.8x), user −65%, RSS
−31%; output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=1862300
ns=1495279576` and `ns=1487881468`, ~803 ns per crossing including the native body, 1.49 s
(~2.7% of interpreter wall).


At `3cc534701` (#1773 error patterns: `ErrorTest`, `ResultTest`, error payload field reads;
with #1772 crypto, which does not touch the linker) the package compiles 1,117 of 1,459
functions (76.55%) and profile-weighted exclusive time is **74.42%** (36.01 s of 48.39 s).
`apply.relocated`'s blocker is now the chain `got_relaxation` → `linktime_site` →
`symbols.definition` → `demangle.shown` (the demangler: recursion, owned list literals,
`ExprStrMatch`), so the 4.41 s stays interpreted until those land. Other refused top-25
unchanged: `merge.rewrite` 1.01 s (`concat_symbols`, an owned `List(Int)`), `object.parse`
1.01 s (`read_crel` → `crel_uleb`: `StmtLoop`), `select_with_roots` 0.49 s (owned `List(Int)`),
`gc.collect` 0.43 s (owned `List(Record)`), `symbols.definition` 0.37 s (`demangle.shown`),
`merge.collect` 0.37 s and `arrange.gather` 0.36 s (a store through a path). Bench (2
alternating rounds, same interpreter, threadripper load 19-22 on both sides): interpreter wall
49,492 / 49,876 ms, user 49,020 / 49,468 ms, RSS 447.2 / 419.6 MB; native wall 16,466 / 16,025
ms, user 16,204 / 15,853 ms, RSS 299.0 / 305.0 MB — wall median **−68% (3.0x)**, user −68%,
RSS −29%; output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=1862301
ns=1185070313` and `ns=1175888435`, ~636 ns per crossing including the native body, 1.18 s
(~2.4% of interpreter wall).

At `506665d2e` (#1774 chunked store path for the interpreter; the new 13 functions are in the
emit/layout paths — `emit.sections.indices`, `emit.symbols.collect_entries`,
`separate_debug.*`, `layout.section_order.layout`, `layout.placement.apply_physical` — none in
the top-25) the package compiles 1,130 of 1,459 functions (77.45%) and profile-weighted
exclusive time is **74.96%** (36.27 s of 48.39 s), up 0.54 pp. The top-25 blocker list is
unchanged from `3cc534701` (`apply.relocated` 4.41 s via `got_relaxation` → ... → the demangler,
`merge.rewrite` 1.01 s `concat_symbols` owned `List(Int)`, `object.parse` 1.01 s `read_crel` →
`crel_uleb` `StmtLoop`, `select_with_roots` 0.49 s owned `List(Int)`, `gc.collect` 0.43 s owned
`List(Record)`, `symbols.definition` 0.37 s `demangle.shown`, `merge.collect` 0.37 s nested
store, `arrange.gather` 0.36 s `sort_chunks`). Bench (2 alternating rounds, same interpreter,
threadripper load 19-24 on both sides): interpreter wall 46,616 / 51,892 ms, user 46,121 /
51,447 ms, RSS 420.5 / 421.1 MB; native wall 15,358 / 15,301 ms, user 14,871 / 15,048 ms, RSS
307.2 / 306.8 MB — wall median **−69% (3.2x)**, user −69%, RSS −27%; output SHA `e710c9c1…`
identical, exit 0. Boundary: `calls=1816310 ns=1131906814` and `ns=1146328564`, ~625 ns per
crossing including the native body, 1.13-1.15 s (~2.3% of interpreter wall).

At `1c99bf397` (#1781 `ExprStrMatch`/`StmtStrMatch`; also carries #1764 native-kit proof merge and
#1780 docs; the intermediate master `f3bfbdcb7` compiled the same 1,130 set as `506665d2e`) the
package compiles 1,140 of 1,459 functions (78.13%): the ten new functions are demangler leaves
(`demangle/cpp.xsh.std_class/std_prefix/std_type/substitution`, `demangle/rust.xsh.basic_type`,
`legacy_*`) plus `linker/boundaries.standard`. Profile-weighted exclusive time stays
**74.96%** (the new functions are outside the top-25; `symbols.definition` still calls uncovered
`demangle.shown`, and the demangler is refused for owned `List(Str)`/`List(Record)`/`List(Shape)`
and recursion). Bench (2 alternating rounds, threadripper load 5.7-10.7 — the quietest post-584
window): interpreter wall 35,850 / 30,661 ms, user 35,553 / 30,440 ms, RSS 452.6 / 447.6 MB;
native wall 10,885 / 10,114 ms, user 10,772 / 10,010 ms, RSS 305.5 / 307.6 MB — wall median
**−70% (3.4x)**, user −70%, RSS −32%; output SHA `e710c9c1…` identical, exit 0. Boundary:
`calls=1816320 ns=833181762` and `ns=776052625`, ~430-458 ns per crossing including the native
body, 0.78-0.83 s (~2.3-2.5% of interpreter wall).

At `3b3987944` (#1775 `StmtLoop`; #1782 is docs only; the intermediate `9b24be313` was superseded
by this master and not measured separately) the package compiles 1,168 of 1,459 functions
(80.05%, +28): the loop statement unlocks the LEB and debug readers — `elf/object.xsh.crel_uleb`,
`crel_sleb`, `read_crel` and `parse` (the 1.01 s hotspot now compiles), `debug/compact.xsh.*`
(9), `debug/dwarf.xsh.*` (7), `debug/reader.xsh.uleb`/`sleb`, `debug/index.write_index`,
`debug/inputs.read_debug_units`, `resolve/select.xsh.contract_parse`/`object_of`/`parse_candidate`.
Profile-weighted exclusive time rises to **77.13%** (37.32 s of 48.39 s, +2.17 pp). What stays
interpreted in the top-25: `apply.relocated` 4.41 s (calls chain `got_relaxation` →
`linktime_site` → `symbols.definition` → `demangle.shown`: owned `List(Str)`/`List(Record)`/
`List(Shape)` and recursion), `merge.rewrite` 1.01 s (`concat_symbols`, an owned `List(Int)`),
`select_with_roots` 0.49 s (an owned `List(Int)`), `gc.collect` 0.43 s (owned `List(Record)`),
`merge.collect` 0.37 s (a nested store), `arrange.gather` 0.36 s (`sort_chunks`, an owned
`List(Record)`). Bench (2 alternating rounds, threadripper load 12-14): interpreter wall
41,155 / 41,213 ms, user 40,859 / 40,954 ms, RSS 452.4 / 451.4 MB; native wall 12,406 / 12,360
ms, user 12,286 / 12,218 ms, RSS 306.4 / 306.4 MB — wall median **−70% (3.3x)**, user −70%, RSS
−32%; output SHA `e710c9c1…` identical, exit 0. Boundary: `calls=1540893 ns=1005929497` and
`ns=992111083`, ~645 ns per crossing including the native body, ~0.99-1.01 s (~2.4% of
interpreter wall); the crossing count fell from 1.82 M because `object.parse`/`read_crel` are now
native on both sides of the call.

At `9b3c10150` (#1776 list concat / owned-list operations; the later `ed6672896` (#1783),
`d13e1ce55` (#1784), `9d61fff3f8` (#1786) and `eec9a304e` (#1788) are docs/TODO only and compile
the same 1,220 functions; re-runs at `d13e1ce55`, load 10.5-15.8: interpreter 37.3/34.8 s vs
native 9.35/8.72 s, boundary 1.12-1.17 s; at `9d61fff3f8`, load 8.0-10.6: interpreter 34.4/34.8 s
vs native 7.92/8.26 s, boundary 0.97-1.01 s; at `eec9a304e`, load 9.4-13.3: interpreter
40.3/33.7 s vs native 8.76/7.93 s, boundary 0.92-1.07 s; at `93c3c8301`, the #1792 codegen lane
with the default translation unchanged: 1,220 functions and 83.00% weighted, load 11.8-14.4:
interpreter 41.6/40.1 s vs native 9.81/9.63 s, RSS 421-423 -> 299-300 MB, boundary 0.99 s for
1,168,901 calls (~844 ns/crossing) — the codegen lane's gains are measured by the quality
ratchet and slopes at `evaluation/native/quality/README.md`; the whole-linker fixture is
dominated by the interpreted `apply.relocated` path and by host load; at `6b6be49bfe`, #1803 (cfg-gates the
native loop checkpoints for warning-deny release builds; carries #1798 codegen round 2), default
translation on a quiet threadripper (load 7.7-8.3): 1,270 functions, interpreter 32.5/32.5 s wall
(32.0/32.2 s user, RSS 450 MB) vs native 8.15/8.05 s wall (8.05/7.94 s user, RSS 303 MB) — 4.0x
wall over the interpreter, boundary 888,615 crossings 2.49/2.46 s, byte-identical output; at
`32007571ea`, #1799 docs on
the #1798 codegen lane, default translation, on a quiet threadripper (load 4.4-6.2): 1,270
functions, interpreter 30.8/31.1 s wall (30.6/30.8 s user, RSS 450-453 MB) vs native 8.11/8.20 s
wall (8.01/8.05 s user, RSS 299-301 MB) — 3.8x wall over the interpreter, boundary 888,615
crossings 2.59 s, byte-identical output; at `e1017cb0f`, #1793/#1794/
#1795 with the default translation unchanged: 1,220 functions, load 13.7-17.1: interpreter
38.9/38.0 s vs native 9.05/8.63 s, boundary 0.90-0.92 s for 1,168,901 calls with
`interpreted_calls=0`; at `743a1b8c5`, #1797 runtime-only (idle reclamation, bound signal
tests) on the default translation: 1,270 functions (same set as `dab860e79`), load 30-39:
interpreter 65.0/49.8 s wall (63.8/49.3 s user) vs native 18.6/16.5 s wall (15.4/16.0 s
user), RSS 450/419 -> 288-298 MB, byte-identical output, boundary 888,615 crossings totaling
5.36 / 5.23 s; at `dab860e79`, #1796 translator leaves on the default translation:
**1,270 of 1,459 functions (87.04%), profile-weighted 86.07%** (41.65 s of 48.39 s, +3.07 pp),
load 51-66 on a busy threadripper: interpreter 63.6/71.0 s wall (56.0/57.6 s user) vs native
26.3/21.4 s wall (17.0/16.8 s user), RSS 448 -> 287-292 MB, byte-identical output, boundary
888,615 crossings totaling 7.63 / 6.18 s inclusive under that load; the 50 newly compiled
functions are `cli/arguments.parse`/`add_input`/`apply`/`hash_style_named`/`icf_named`,
`dynamic/hash.sysv`, `dynamic/plt.{arm64_entry,entries,entry,got_entry,got_plt,header}`,
`dynamic/versions.plan`, `emit/endbr.rewrite`, `emit/image.serialize`,
`emit/late.{got_plt_table,plt_table}`, `emit/relocatable.check_tls`,
`emit/symbols.{build,build_emitted}`, `io/inputs.{change,kind_of}`,
`layout/merge.{collect,merge}`, `layout/placement.{check_overlaps,validate_sections}`,
`layout/segments.check`, `layout/thunks.{check_input,plan}` and others; the only top-25
interpreted functions left are `apply.relocated` (blocked through `got_relaxation` by the
demangler's recursion, 85 ms / 12 functions) and `symbols.definition` (via `demangle.shown`),
i.e. the hybrid targets; the next default unlocks are recursion (85 ms, 12 functions),
`ExprPathReadBytes`, `ExprSelfCall`, `Tag`-in-`List(Tag)` membership, `ExprCapture`, a `Path`
parameter, `ExprPathReadText`, `ExprModuleCall`) the package compiles 1,220 of 1,459
functions (83.61%, +52) and profile-weighted exclusive time jumps to **83.00%** (40.17 s of
48.39 s, +5.87 pp). The new set covers almost everything that was refused for owned lists:
`contracts/object.xsh.concat_symbols`, `layout/merge.xsh.rewrite` (1.01 s), `layout/arrange.xsh.gather`,
`layout/debug_sort.xsh.sort_chunks`, `resolve/select.xsh.select_with_roots` (0.49 s) and
`resolve/gc.xsh.collect` (0.43 s), demangler assembly (`demangle/cpp.xsh.push`, `pushed`,
`reversed`, `quals_of`, `demangle/rust.xsh.ident_text`, `punycode`), the emit/image writers
(`emit/image.xsh.pack_image`, `ordered_pack`, `emit/relocatable.xsh.write`, `emit/compressed.xsh.encode`,
`emit/separate_debug.xsh.with_debuglink`), `codec/zstd_writer.xsh.*` (8 fns), `linker/ehframe.xsh.construct`,
`linker/versioning.xsh.resolve_import`, `dynamic/relr.xsh.android`, `report/dependencies.xsh.lines`,
`debug/inputs.xsh.read_units`/`read_pubnames`, `version/matcher.xsh.build`, `link.xsh.relocatable_part`.
What stays interpreted in the top-25: `apply.relocated` 4.41 s — its chain still ends at
`demangle/demangle.xsh.display`, refused for **recursion** (the C++ demangler's recursive
`function_type`/`array_type`/`member_pointer`/`expand`/`read_type`/`name`/`nested`/`special`/
`template_args` and `template_arg`/`unqualified` `ExprSelfCall`, plus membership of `Tag` in
`List(Tag)` in `wrap`) — and `symbols.definition` 0.37 s through the same `demangle.shown`,
plus `merge.collect` 0.37 s (a nested store into a list of `Map(Int, Record)`). Unlock ranking
is now: a checked or compound store (+0.63 s, 5 fns), a block without a value, recursion
(+0.08 s, 11 fns), record-target-not-key-value, a computed default, a call inside an operand.
Bench (2 alternating rounds, threadripper load 9.9-10.4): interpreter wall 36,851 / 40,745 ms,
user 36,619 / 40,442 ms, RSS 453.9 / 453.6 MB; native wall 9,481 / 9,666 ms, user 9,381 / 9,555
ms, RSS 299.3 / 300.9 MB — wall median **−75% (4.0x)**, user −75%, RSS −34%; output SHA
`e710c9c1…` identical, exit 0. Boundary: `calls=1168901 ns=1115299477` and `ns=1165422851`,
~954-997 ns per crossing including the native body, 1.12-1.17 s (~2.9-3.2% of interpreter wall).

Remaining blockers among the top-25 at 609: a
pipeline whose stages are not enumerate 6.18 s (`apply.relocated` 4.83, `select_with_roots`
0.91, `arrange.gather` 0.44), `StmtMatch` 5.74, `constant List` + `ExprSlice` + `ResultOk`/`ResultErr`
4.41 each (`inflate.zlib` 4.41), record spread 3.48 (`object.parse` 1.58, `merge.rewrite` 1.38,
`gc.collect` 0.52), a condition with a pattern 3.21, a checked or compound store 2.67
(`inflate.build`), `ExprTag` 1.38 (`merge.rewrite`), uncovered leaves `arrange.edges`
(`arrange.address_of` 0.70) and `amd64.signed` (`amd64.encode` 0.67), a match for null on
anything but an optional 0.65 (`read_symbol_columns`), membership of `Str` in `Map(Str, Int)`
0.45 (`got.collect`).

### Interpreter-to-native boundary overhead (`XSH_NATIVE_BOUNDARY_STATS=1`)

The `70eae808a` native-program build (443 functions, no Bytes) prints on stderr:

| round | boundary calls | boundary ns | ns per call | interpreter wall / user | native wall / user |
| --- | ---: | ---: | ---: | --- | --- |
| 1 | 1,456,628 | 140,622,930 | 96.5 | 50.8 / 50.3 s (load 28.1) | 47.1 / 46.8 s (load 24.5) |
| 2 | 1,456,628 | 144,057,548 | 98.9 | 46.3 / 45.9 s (load 17.3) | 47.1 / 46.9 s (load 20.9) |

The boundary costs about 97 ns per crossing: 141-144 ms in total, 0.3% of the interpreter's
wall time, so the whole cost of a compiled-function call is the native body itself. With the
Bytes regression in that build the compiled set was only word helpers, so wall barely moved
(-0.4%); the 495-function build without boundary counters measured -16% wall.

At the 584-function build (`5ee713296`, with `inflate.decode` inside native code) the counters
read `xsh-native-boundary calls=2001173 ns=591095333` and `calls=2001173 ns=629414221` in the
two rounds: 2.0 M crossings, 295-315 ns per crossing including the native body (which now runs
the decode loops), 0.59-0.63 s in total — about 1% of the interpreter's wall (47.6-61.6 s) —
against a native wall of 27.7-31.4 s.

### Boundary call-count sweep (aarch64, lab substrate lane, XSH `ad9f3655c`)

A sweep over a tiny covered leaf (`locate`, binary search over 256 ints, called 1..1M times
from an interpreted `main`; lab master `53da65f0`, `xld-perf/native-boundary/`, load 44.8-49.0):
interpreted user slope 3,305 ns/call against 577 ns/call native between 100k and 1M calls
(-2,728 ns/call, -82.5% end to end); the crossing plus native body is ~54-58 ns/call at steady
state (boundary counter, 100k calls), the interpreted main loop floor is ~519 ns/call, and
the interpreted leaf alone is ~2,786 ns/call. Startup (count 10): 4.8 ms interpreted against
4.3 ms native (image verification); a single first crossing costs 2.7-146 us. This separates
the per-call boundary cost from the native body and confirms that a compiled leaf pays off at
roughly 50x its interpreted time.

### Hybrid execution evidence (native-to-interpreted calls for unsupported callees)

The 2026-12-28 owner steering asks XSH for a generic native-to-interpreted call boundary so an
otherwise compilable kernel is not held interpreted by a transitive, rarely taken callee. The
motivating workload is the unchanged linker at `9b3c10150` (83.0% profile-weighted; `prof-68e-main.json`,
48.39 s of exclusive proc/pure time in the fixture link):

- `reloc/apply.xsh.relocated` is the largest interpreted function and the largest hotspot left:
  **5,119 calls, 4,413 ms exclusive, 8,012 ms inclusive** — 9.1% of exclusive time and 16.6% of
  the link's inclusive time under its call tree. Every other function on the path compiles
  (`concat_symbols`, `merge.rewrite`, `select_with_roots`, `gc.collect` landed at #1776;
  `got_relaxation`, `linktime_site` are small leaves).
- The block is transitive: `relocated` calls `got_relaxation` (13 calls per link) →
  `linktime_site` (13) → `symbols.definition` (13 of its 219,697 calls) → `demangle.shown` →
  `demangle.display`, refused because the C++ demangler recurses (`function_type`, `array_type`,
  `member_pointer`, `expand`, `read_type`, `name`, `nested`, `special`, `template_args`, plus
  `ExprSelfCall` in `template_arg`/`unqualified` and `Tag`-in-`List(Tag)` membership in `wrap`).
- The demangler itself is cheap: all `demangle/*.xsh` functions together take **169 ms
exclusive (0.35% of the link)**; `demangle_cpp` is called 24,556 times (34.8 ms exclusive,
170 ms inclusive) mostly from version names (`linker/versioning.xsh`), and `shown` is on
  diagnostic paths only. Paying a boundary per call — the measured crossing cost is ~430-1000 ns
  including the native body (section above) — for 13 calls per link (~12 us) instead of leaving
  8.0 s of inclusive time interpreted is the trade the boundary buys.
- What the boundary must preserve, as specified to XSH: verified native-to-interpreted call
  boundaries with explicit verification, correct error propagation, resource semantics (no leak
  on unwind), bounded interruption behaviour, call-depth limits carried across the boundary,
  error attribution (source positions) and interpreter/native differential qualification; then
  measure crossing frequency and overhead on this fixture and the whole-program xld gate.

XSH owns the boundary as a compiler capability; xld re-measures coverage, crossing counts,
overhead and the fixture bench once it exists, and the six-kernel Rust-parity ratchet
(`conformance/quality.tsv`, `make quality`) carries measured code-quality deltas as codegen
work (typed arithmetic, container access, polling) lands. No linker-specific compiler
exceptions, PGO or safety-semantic relaxation.

**Measured at XSH `5f61f6097` (#1793, `native-lex package --hybrid`, opt-in; default package
unchanged):**

- `package --hybrid src/main.xsh` compiles **1,307 of 1,459 functions (89.58%)** with
  `boundaries: 56 sites in 39 functions`; profile-weighted exclusive time **96.33%** (46.61 s
  of 48.39 s) against 83.00% (40.17 s) for the default package (1,220 functions; its
  `compiled.rs` differs only by the empty `boundaries: &[]` field on each native entry).
- Newly compiled (+87): `reloc/apply.xsh.relocated` and its whole chain — `got_relaxation`,
  `linktime_site`, `resolve/symbols.xsh.definition`, and the demangler (`demangle.shown`,
  `display`, `demangle_cpp`, `demangle_rust`, `cpp.xsh.demangle_cpp`, `rust.xsh.demangle_rust`,
  `demangle_v0`) — plus `emit/late.xsh.*` (`dynsym_table`, `got_plt_table`, `plt_table`, `table`,
  `contents`, `dynsym_over_limit`), `emit/image.xsh.*` (`relocate`, `section_bytes`,
  `chunk_contents`, `piece_contents`), `emit/relocatable.xsh.combine`, `emit/relocs.xsh.encode_chunk`,
  `emit/digest.xsh.note_bytes`/`stamp`, `layout/thunks.xsh.plan`, `placed_thunks.*`,
  `thunk_layout.place`, `section_start.layout`, `layout/merge.xsh.merge`, `debug/compact.xsh.compact`/
  `chunk_data`, `debug/index.xsh.prepare_index`, `dynamic/hash.xsh.gnu`, `linker/boundaries.xsh.part`/
  `overridden`, `io/inputs.xsh.*`, `io/scripts.xsh.*`, `io/response_files.xsh.*`,
  `io/files.xsh.staged_path`, `io/version_files.xsh.read`, `cli/arguments.xsh.parse`, stdlib
  `template.*` helpers.
- Remaining top-25 interpreted: only `layout/merge.xsh.collect` (0.37 s, a nested store). The
  unlock list is now a checked or compound store (+0.63 s, 5 fns), a block without a value,
  recursion (11 fns), record-target-not-key-value, a computed default, a call inside an operand.
- Fixture (2 alternating rounds, threadripper load 13.4-16.2): interpreter wall 44.2 / 42.3 s
  (user 43.8 / 41.9 s, RSS 419-423 MB); **hybrid native wall 5.23 / 5.22 s (user 4.79 / 4.83 s,
  RSS 300.8 / 301.5 MB)** — **-76% wall against the interpreter (8.4x)**, exit 0, output SHA
  `e710c9c1…` identical. The non-hybrid native fixture at `93c3c8301` (#1792 codegen lane,
  load 11.8-14.4) was 9.81 / 9.63 s wall (9.61 / 9.48 s user): hybrid is another **1.87x**
  faster.
- Boundary counters (`XSH_NATIVE_BOUNDARY_STATS=1`):
  `xsh-native-boundary calls=307395 ns=4510738289 interpreted_calls=52961 interpreted_ns=1631329236`
  and `ns=4505529038 interpreted_ns=1573695339` in round 2. Interpreter→native crossings fell
  from 1,168,901 in the default build to 307,395 — more of the link now runs inside native code.
  The native→interpreted boundary is **52,961 calls taking 1.57-1.63 s (~30 µs per call)** —
  these are the remaining interpreted functions (e.g. `merge.collect`, refused for a nested
  store), doing real work inside; the 4.51 s inside interpreter→native calls (inclusive of
  nested interpreted time) dominates the 5.2 s wall.
- Whole-program gate on the default translation: 1,220 functions, unchanged set, `native-program`
  compiles and the fixture output SHA is identical (`40da35c`); the hybrid package builds the
  same way.

**Measured at XSH `dab860e79` (#1793 + #1795 + #1796):** the default package now compiles 1,270
functions (above), and `package --hybrid src/main.xsh` compiles **1,352 of 1,459 functions
(92.66%, +82 over default)**, profile-weighted **98.99%**, with **`boundaries: 33 sites in 24
functions`** (down from 56 sites in 39 functions). The +82 are the demangler (`demangle.shown`,
`display`, `demangle_cpp`, `demangle_rust`, `cpp.xsh.demangle_cpp`, `rust.xsh.demangle_rust`,
`demangle_v0`, the `cpp` recursion functions with boundaries), `emit/image.xsh.image`/`relocate`/
`section_bytes`/`chunk_contents`/`piece_contents`, `emit/late.xsh.contents`/`dynsym_table`/
`dynsym_over_limit`, `emit/digest.xsh.*`, `debug/compact.xsh.compact`/`chunk_data`,
`debug/index.xsh.prepare_index`, `dynamic/hash.xsh.gnu`, stdlib `template.*` and
`reloc/apply.xsh.relocated`; the remaining interpreted functions are mostly the demangler
recursion leaves (`cpp.xsh.types_until`, `function_type`, `array_type`, `member_pointer`),
`io/host_paths.host`/`shown` (`Path` parameters), `io/response_files.xsh.read_text`/
`expand_one`, `debug/index.xsh.cardinality` (`Float`).
Fixture (2 alternating rounds, threadripper load 17.9-19.1): interpreter wall 39.63 / 41.51 s
(user 39.17 / 39.19 s, RSS 447 / 420 MB); **hybrid native wall 7.26 / 5.58 s (user 5.38 /
5.42 s, RSS 293.1 / 295.9 MB)** — 7.2x faster than the interpreter in user CPU, exit 0, output
SHA `e710c9c1…` identical. Against the non-hybrid build at this master (user 17.0 / 16.8 s,
measured at load 51-66) hybrid is ~3.1x in user CPU; against the non-hybrid build at
`5f61f6097`'s predecessor (9.61 / 9.48 s user at load 11.8-14.4) it is ~1.8x.
Boundary counters (`XSH_NATIVE_BOUNDARY_STATS=1`):
`xsh-native-boundary calls=10254 ns=6049324436 interpreted_calls=2531 interpreted_ns=954742709`
(round 2: `ns=5051610887 interpreted_ns=99372293`). Interpreter→native crossings fell from
888,615 (default build at this master) to **10,254**, and the native→interpreted boundary from
52,961 calls (5f61f6097) to **2,531 calls** (99-955 ms on the loaded host, most of it the
remaining demangler recursion work) — the +50 default functions absorbed most of what hybrid
had to bridge.

**At `1f621b3a0` (#1798 codegen round 2; hybrid set unchanged):** `package --hybrid` compiles the
same 1,352 of 1,459 functions with `boundaries: 33 sites in 24 functions`; fixture (2 rounds,
load 19.5-25.9): interpreter 50.25/47.16 s wall (49.77/46.67 s user, RSS 423/449 MB) vs hybrid
native 7.23/6.91 s wall (6.85/6.74 s user, RSS 299/303 MB), output SHA `e710c9c1…` identical;
boundary `calls=10254 ns=6448696214 interpreted_calls=2531 interpreted_ns=376514991` (round 2:
`ns=6142816646`, `interpreted_ns=152097171`). The user-CPU ratio over the interpreter is
unchanged (7.27x vs 7.28x at `dab860e79`; the interpreter also ran ~27% slower at this higher
load). The six-kernel ratchet at this master improved sharply (search 76->15 ms, merge
60->15 ms, `evaluation/native/quality/README.md`), so the whole-link wall is now dominated by
the 6.1-6.4 s inclusive inside interpreter->native calls — the target of the hybrid
self-profile.

**At `351069fe4` (#1806 codegen round 3: `Shape::field_list_store` and `Runtime::bytes_with_handover`):**
default translation 1,270 of 1,459 functions (same set), `native-program` compiles (109,446,768 B);
hybrid `package --hybrid` 1,352 of 1,459, `boundaries: 33 sites in 24 functions` (110,681,200 B).
Fixture (2 rounds, load 2.6-7.1): interpreter 33.94/35.75 s wall (33.64/35.40 s user, RSS 421-426
MB) vs **hybrid native 1.73/1.78 s wall (1.60/1.65 s user, RSS 301 MB)** — **~20x wall / 21x user
CPU over the interpreter** (7.27x at `1f621b3a0`) and 3.9x over the `1f621b3a0` hybrid (6.85 s
user). Boundary `calls=10254 ns=1272267003 interpreted_calls=2531 interpreted_ns=91523063`
(round 2: `ns=1311685092`, `interpreted_ns=96609157`) — the inclusive boundary time fell from
6.45 s to 1.27 s. The default (non-hybrid) build at the same load: 5.89/5.94 s wall (5.80/5.85 s
user, RSS 303 MB) against interpreter 30.1/29.6 s — 5.1x wall (3.8x at #1798), boundary 888,615
crossings 0.77/0.78 s (was 2.49/2.46 s). Output SHA `e710c9c1…` identical everywhere. At
`554579b72` (#1805 guest-memory ownership, #1804 net.wait_any, #1803 on #1806), default chain:
1,270 of 1,459 functions; load 10.8-13.3: interpreter 42.2/37.8 s wall (41.8/37.6 s user) vs
native 8.43/8.24 s wall (8.30/8.13 s user, RSS 301 MB), boundary 888,615 crossings 1.10-1.12 s
inclusive, `interpreted_calls=0`, byte-identical output. (The pin target `release-554579b72` will
carry #1800 + #1804 + #1805 + #1806 + #1803.) At `cb52a26cf` (#1808 docs on #1804/#1805): 1,270
functions; load 8.1-9.2: interpreter 35.3/35.8 s wall (35.0/35.6 s user) vs native 6.67/6.85 s
wall (6.56/6.73 s user, RSS 300 MB), boundary 888,615 crossings 0.88 s, `interpreted_calls=0`,
byte-identical output. At `866a71b52` (#1810 warm prepared-cache work on 7455894643): 1,270
functions, native-program builds; bench at load 28-42: interpreter 73.0/53.9 s wall (63.0/50.3 s
user) vs native 10.9/10.1 s wall (10.6/9.9 s user, RSS 298 MB), boundary 888,615 crossings
1.35-1.54 s, `interpreted_calls=0`, byte-identical output. At `0a7fcdc960` (#1812 docs on it):
1,270 functions; load 14.4-15.5: interpreter 44.1/44.9 s wall (43.7/44.5 s user) vs native
9.32/8.52 s wall (9.05/8.39 s user, RSS 290-294 MB), boundary 888,615 crossings 1.14-1.35 s,
`interpreted_calls=0`, byte-identical output. At `7b8199fdc7` (#1814 secret-prompt fix on it):
1,270 functions, native-program builds; bench at load 26-36: interpreter 53.9/47.3 s wall
(52.0/46.9 s user) vs native 9.89/10.14 s wall (9.37/9.99 s user, RSS 290-297 MB), boundary
888,615 crossings ~1.2 s, `interpreted_calls=0`, byte-identical output.
Whole-program gate at `351069fe4`: default compiles and hybrid compiles (1,352 fns, boundaries
line) and the fixture output SHA equals the interpreter's in both modes.

### Hybrid self-profile (first): XSH `1f621b3a0`, x86_64

The 2026-12-29 owner steering asks to profile the hybrid executable itself rather than the
historical interpreter profile. Receipt: `evaluation/native/hybrid-profile-1f62.txt` (timing,
boundary stats and the stop-sample summary). Method: `XLD_TIMING` gives per-phase wall/CPU ticks
and RSS from the linker's own marks; `XSH_NATIVE_BOUNDARY_STATS=1` gives the crossing counts;
function self-time comes from 52 gdb stop-samples (a gdb Python sampler interrupts its own child
at ~0.12 s because `ptrace_scope=1` forbids attaching; `perf` is not in the lab image).

Run: hybrid native-program at `1f621b3a0` (`package --hybrid src/main.xsh`: 1,352/1,459 functions,
33 boundary sites in 24 functions), fixture 1,217 objects, load ~13-16: wall 6.96 s, user 6.71 s,
max RSS 295 MB; interpreter->native `calls=10270 ns=6.16 s` inclusive, native->interpreted
`interpreted_calls=2531 interpreted_ns=0.136 s`.

Phase profile (CPU ticks, 10 ms; interpreter baseline at the pin in parentheses): `relocate`
**1.95 s** (6.67), `resolve` **1.55 s** (1.27), `gc` **1.50 s** (1.87), `select` 0.48 (16.53),
`merge` 0.46 (8.35), `load` 0.11 (0.10), `prepass` 0.10 (0.66), `dynamic` 0.09 (0.70), `layout`
0.09 (1.17), `publish` 0.05 (0.04), `emit` 0.04 (0.45), total 6.81 s (37.90).

Function profile (first compiled xld function per stop): `version/assign.xsh.assign` (via
`linker/versioning.xsh.apply`, called twice per link) **20/52 stops**; `reloc/apply.xsh.relocated`
(via `emit/image.xsh.relocate` -> `image.piece_contents`) **12/52**; then 1-2 stops each in
`inflate.decode`, `inputs.load_all`, `elf.u32`, `symbols.resolve`, `gc.collect`, `merge.collect`,
`xxh3.mix16`, `merge.rewrite`, `boundaries.overridden`, `place_layout`, `unresolved_weak`,
`symbol_place_tag`, the interpreter's `FullVerifier` during interpreted calls, and
`lowered_value_fits`/`lowered_value_matches_param` shape checks.

What the leaves say, generically for XSH (no linker-specific change):

1. **`Runtime::list_store` copies a whole shared list per element store.** Every `assign` sample
   is `Runtime::list_store` -> `lowered_run::store_list_item` -> `replace_shared_list_item` ->
   `make_mut_shared_list` -> `Arc<Vec<LoweredValue>>::make_mut` -> `clone_from_ref_in` ->
   `Vec<LoweredValue>::clone` (12 stops) and `Arc::drop_slow` -> `drop_glue<LoweredValue>` (6 stops).
   The `gc` + `resolve` segments (3.05 s = 45% of CPU, where the two `versioning.apply` calls live)
   are the slowest remaining work and were *not* accelerated relative to the interpreter. If the
   list's Arc is shared (refcount > 1) every `list[i] = x` clones the vector, so making the mutating
   list uniquely owned on the compiled path (translator: avoid retaining a second Arc when the
   record's list is passed/borrowed; or a dense/unboxed list store for records; or the runtime
   dropping the other reference before `list_store`) is the highest-leverage generic fix.
2. **`Runtime::bytes_with` memcpy per relocation patch.** All 12 `relocated` samples are
   `xsh_693_relocated` -> `Runtime::bytes_with` -> `memcpy`: each relocation application copies
   the field bytes. An in-place/mutable view (when the `Bytes` is uniquely owned) or a
   `bytes_patch`/`bytes_set`-style fast path would cut `relocate` (1.95 s, the largest phase)
   toward the compiled arithmetic.
3. Smaller: argument shape checks (`lowered_value_fits` / `lowered_value_matches_param` /
   `CheckedRecord::accepts_shared`, 2 stops), the interpreter's `FullVerifier` `verify_schemes`
   during the 2,531 interpreted calls (2 stops), `symbols.resolve` BTreeMap insert via
   `store_map_entry`/`MapKey::cmp` (1 stop), allocator page populate (1 stop). RSS peak 295 MB
   (interpreter 423-449 MB, non-hybrid native 299-303 MB) and the two copy sites above are also
   the allocation hot spots (vector clones and Arc drops).

Caveat: 52 stops, so +-1 stop is ~2%; a repeat with more stops per phase will refine the split.
A tighter repeat (3 runs at 0.05 s, 232 stops with a worker-thread stack; same file) gives:
`version/assign.xsh.assign` **100 stops (43.1%)**, `reloc/apply.xsh.relocated` **60 (25.9%)** —
the two are **69%** of samples — then `symbols.resolve` 7, `inflate.decode` 5, the interpreter's
`FullVerifier` 4, `merge.collect` 4, and 3 each for `inputs.load_all`, `select_with_roots`,
`gc.collect`, `merge.rewrite`, `merge_visibility`, `arrange.address_of`; leaf frames:
`Vec<LoweredValue>::clone` 67, `memcpy` 61, `drop_glue<LoweredValue>` 24, `LoweredValue::clone`
22 (`memcmp` 6, `verify_schemes` 4). The two copy/clone sites are 77% of leaf frames.

**After codegen round 3 (`351069fe4`, #1806): both targeted sites are gone.** Hybrid
self-profile at `351069fe4` (load ~6-7; 3 runs at 0.05 s, 40+40+39 stops, 104 with a worker
stack): wall 2.03 s, user 1.84 s, RSS 294.5 MB; boundary `calls=10270 ns=1474611533
interpreted_calls=2531 interpreted_ns=128819785`. Stop shares: **`version/assign.xsh.assign` 0
of 104 (43.1% before)**, **`reloc/apply.xsh.relocated` 5 (4.8%, 25.9% before)**; the
distribution is now flat: `inputs.load_all` 6, `merge.collect` 6, `merge.rewrite` 6,
`inflate.decode` 5, `symbols.resolve` 5, `apply.relocated` 5, `versioning.apply` 4,
`gc.collect` 4, then 3 each `select_with_roots`, `read_relocation_columns`, `object.parse`,
`merge_visibility`, `definition`, `build`, `lowered_value_fits` (3), `verify_schemes` (2),
`Shape::record` (2). Leaf frames: `drop_glue<LoweredValue>` 14, `LoweredValue::clone` 14,
`memcmp` 10, `memcpy` 5, `Vec<LoweredValue>::clone` 4 (was 67), `lowered_value_fits` 3,
`madvise` 3, `native_lex::push` 3. Phase CPU ticks (10 ms): load 9, select 37, prepass 7,
**gc 19** (was 150; contains the two `versioning.apply` calls), icf 1, merge 32, **resolve 22**
(was 155), dynamic 6, resolve2 1, layout 6, **relocate 18** (was 195), pack 0, emit 3, stamp 0,
publish 3 — 1.64 s total (was 6.43 s; 0.29 s init/exit). Every phase is now under 0.4 s.
The remaining generic items are the flat 3-6-stop spread above: `drop_glue`/`LoweredValue::clone`
(list/record value cloning in `merge.collect`/`rewrite`), `lowered_value_fits` shape checks,
`madvise` allocator page populate, `memcmp`, `verify_schemes` during interpreted calls.

**Sampler provenance (owner direction, 2026-12-29):** runtime profiling is XSH's to own. XSH-738
landed as XSH master `cfa54799f` (#1820): the runtime `xsht-native-profile/1` profiler samples
interpreted, native and hybrid execution with `XSH_NATIVE_PROFILE` (SIGPROF stacks and
per-function call/allocation/COW/boundary counters); `xsht profile` aggregation is #1821 (both in
`release-df05e890c`/`release-7c7137dd1`). `evaluation/native/profile-hybrid.sh` now drives
`xsht profile --hybrid` (it builds the translator and a profiling-profile native-program, runs
the fixture link under the sampler and writes the `xsht-profile/1` JSON report with samples,
allocations, copy-on-write, boundary sites and the linker's `XLD_TIMING` phases); the re-taken
attribution is below. The GDB/Python stop-sampler here (`evaluation/native/sample-hybrid.sh`,
`sample.py`) stays the independent validation oracle; its per-function agreement with the runtime
profiler is recorded below and in `evaluation/native/hybrid-profile-cfa5479.txt`. GDB and perf
stay independent validation oracles only, not required for routine hillclimbs.

### Hybrid self-profile with `xsht profile --hybrid` (XSH `7c7137dd1`, xld main `0fec2c4`)

Re-taken with the XSH runtime profiler at the pinned release (`7c7137dd1b086b7ac280bb64c00ca0c1fb177fd1`)
by `evaluation/native/profile-hybrid.sh 7c7` on threadripper (2026-12-30 03:17–03:32Z; first run
builds the debug native-lex and profiling native-program into a cargo target cache, ~14 min; the
link itself is 1.75 s). Receipt: `evaluation/native/hybrid-profile-7c7.txt` (report stdout and
the XLD_TIMING marks). `native-lex package --hybrid src/main.xsh` compiles 1,355 of 1,463
functions (the `5997daa` fix is in); 108 interpreted.

Fixture link, report (`xsht-profile/1`): **144 samples at 100 Hz, 0 dropped, wall 1.75 s**,
output 6,393,936 B `e710c9c1…` identical. Exclusive sample shares (10 ms per sample):
`io/inputs.xsh.add_file` **23 (16 %)** (interpreted, 1,222 calls — the `load` phase boundary),
`layout/merge.xsh.collect` 8, `reloc/apply.xsh.relocated` 7, `layout/merge.xsh.rewrite` 7,
`resolve/symbols.xsh.resolve` 6, `codec/inflate.xsh.zlib` 6, `codec/inflate.xsh.decode` 5
(667,421 calls), `elf/object.xsh.parse` 5, `resolve/symbols.xsh.definition` 4, then 3 each
`report/paths.xsh.clean`, `symbols.merge_visibility`, `select.select_with_roots`; 2 each
`symbols.duplicates`, `arrange.gather`, `inflate.build`, `object.read_relocation_columns`,
`gc.collect`. (The GDB-oracle run at `cfa54799f` on main `7e1b03d` had the same flat
distribution — `collect` 5.7 %, `relocated` 5.2 %, `decode` 4.3 %, `resolve` 3.9 % — and the
interpreted `add_file` share was 3.3 % there; the difference is load-dependent, the fixture is
a 1.75 s link.)

**Allocations**: 7,772,189 events, **4,849,465,255 B (4.85 GB)**, peak live **203,457,573 B**;
top by bytes: `layout/merge.xsh.collect` **3.53 GB (73 % of allocated bytes, 430k events, 12 MB
peak)** — `Section` records built during merge — then `io/inputs.xsh.add_file` 152 MB,
`resolve/gc.xsh.collect` 123 MB, `codec/inflate.xsh.decode` 122 MB (841k events, 64 MB peak),
`layout/merge.xsh.rewrite` 113 MB (1.09M events), `resolve/symbols.xsh.resolve` 76 MB,
`arrange.place_layout` 66 MB, `reloc/apply.xsh.relocated` 65 MB, `elf/object.xsh.parse` 62 MB,
`cli/arguments.xsh.add_input` 54 MB.

**Copy-on-write**: 15,019 events, 5,053,465 items, 165,425,664 B: `list-copy-on-write` 8,779
events/113.7 MB, `list-append-copy-on-write` 2,414/47.9 MB, `bytes-copy-on-write`
3,826/3.8 MB. Top sites: `resolve/gc.xsh.collect` 107.7 MB (5,073 events), `io/inputs.xsh.add_file`
47.8 MB, `reloc/apply.xsh.relocated` 3.8 MB, `linker/ehframe.xsh.scan` 2.8 MB,
`layout/merge.xsh.rewrite` 1.66 MB, `contracts/object.xsh.update_symbols` 0.92 MB,
`linker/property.xsh.construct` 0.62 MB.

**Boundary**: interpreted calls 2,459 / 260.7 ms, native calls 5,293 / 1,257.3 ms. Top inclusive
sites: `select.select_with_roots` 301 ms (native), `inputs.load_all` 259 ms (native),
interpreted `io/inputs.xsh.add_file` 259 ms (1,222 calls), `layout/merge.xsh.merge` 187 ms,
`emit/image.xsh.relocate` 154 ms, `resolve/gc.xsh.collect` 69 ms, `merge_visibility` 31 ms,
`image.serialize` 23 ms, `symbols.duplicates` 21 ms, `symbols.resolve` 21 ms.

**Phases** (`XLD_TIMING`, 10 ms ticks): load 261 ms (7), select 327 (33), prepass 66 (5),
gc 94 (9), icf 5 (0), merge 265 (26), resolve 103 (10), dynamic 49 (4), resolve2 5 (1),
layout 49 (4), relocate 160 (16), pack 14 (0), emit 24 (2), stamp 32 (3), publish 24 (2);
RSS 147 → 283 MB.

### Hybrid self-profile validation: runtime profiler vs GDB oracle (`cfa54799f`, #1820)

Validated against XSH master `cfa54799f` on the unchanged xld linker at main `7e1b03d`
(x86_64 threadripper, lab image `xld-lab:ba1bb90d79832760`, load 14-69 shared). The #1821 branch
was not needed (it changes only `xsht` aggregation). `native-lex package --hybrid src/main.xsh`
at `cfa54799f` compiles 1,354 of 1,463 functions with `boundaries: 33 sites in 24 functions`;
the `native-program` (111,766,360 B, sha256 `d3fd505f…`) is the same binary for plain, profiled
(`XSH_NATIVE_PROFILE=/out/prof.json`, `XSH_NATIVE_PROFILE_HZ=100`) and GDB runs. Two workloads:
the `sample-hybrid.sh` x86_64 runtime fixture (1,217 objects, full static link; 6,393,936 B
output sha256 `e710c9c1…` in every run) and workload 1, the complete XSH runtime link (3,446
objects, `~/fleet-link/w1/musl/argv-flat-resolved.txt` with `-o` redirected to the output dir;
41,880,720 B sha256 `3818e016…` identical plain/profiled/GDB and equal to fleet-link's hybrid
output). GDB sampling: `sample.py` on the same binary and argv (`SAMPLE_INTERVAL` 0.05 s fixture,
0.12 s workload 1); stops before the evaluation worker `Thread 2` exists are image preparation
(`FullVerifier`/`verify_schemes`, before `native_profile::begin`) and are excluded; a stop's
function is the first `xsh_<index>_` compiled frame on that thread, and the profiler share is
`stacks[].count` grouped by `leaf: "xsh:<index>"` through `functions[]`.

**Profiler JSON sanity.** Fixture: 210 samples at 100 Hz (0 dropped), 232 allocation functions:
9.28M events / 4,888,572,069 B (4.553 GiB) / 206.9 MB peak live; COW 15,019 events (5.05M
items, 165.4 MB); 78 boundary sites / 12,555 calls (top inclusive: `select_with_roots` 387 ms,
`merge` 278 ms, `relocate` 197 ms, `gc.collect` 93 ms, `load_all` 77 ms). Workload 1: 2,184
samples (0 dropped), 61.5M allocation events / 18.47 GB / 896.8 MB peak; COW 123,190 events
(117.0M items, 3.77 GB); 142 boundary sites / 754,303 calls (`gc.collect` 1.70 s inclusive,
`image.relocate` 1.33 s, `scan_objects` 552 ms over 3,886 calls, interpreted `add_file` 491 ms
over 3,448 calls). Allocation totals vary by <0.01% across runs; COW and boundary site/call
counts are exact across runs. The earlier XSH report on a different fixture (`xld -r`, aarch64
1,309 objects: 78 samples, 484 sites, 8.78M events / 4.55 GB / 214 MB peak, COW 13,313, +6.1%
overhead) matches these magnitudes (4.553 GiB is their 4.55 GB; workloads and revisions differ).

Caveats found in the JSON: on this static-PIE musl binary every `stacks[].frames` entry is
`unknown:<pc>` (the profiler's load-bias lookup did not apply the PIE slide) and 92% of chains
have depth 1 (no frame pointers in the verification profile); per-function `leaf` attribution is
independent of frame symbolization. A 1,000 Hz run with ASLR disabled (`personality`) and raw PCs
symbolized with `nm -S` gave 1,776 samples, 0 dropped, identical output, and 1,208 compiled-leaf
samples: 1,010 PCs in runtime helpers called from the leaf, 182 in the leaf function itself, 16
(1.3%) in a callee prologue before its `profile_frame` (leaf = caller). `leaf=None` is the
interpreted top-level entry (`main`, compiled=false) and its driver helpers: fixture 32.6% of
samples vs 34.9% of gdb stops with no compiled frame; workload 1 44.0% vs 47.3%.

**Oracle shares (ratio = profiler/gdb).** Fixture: 64 gdb runs, 2,580 run stops (292 preparation
stops excluded; ~40 stops/run) against 3,075 samples from 15 clean profiler runs (stalled runs
with dropped samples excluded). Workload 1: 5 gdb runs, 924 run stops against 8,716 samples from
4 runs. Full table with every >=5-stop function in
`evaluation/native/hybrid-profile-cfa5479.txt`.

| function | fixture gdb % | profiler % | ratio | workload 1 gdb % | profiler % | ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `layout/merge.xsh.collect` | 5.50% | 5.69% | 1.03 | — | — | — |
| `reloc/apply.xsh.relocated` | 5.16% | 5.17% | 1.00 | 0.76% | 1.15% | 1.51 |
| `codec/inflate.xsh.decode` | 3.95% | 4.26% | 1.08 | — | — | — |
| `resolve/symbols.xsh.resolve` | 3.64% | 3.90% | 1.07 | 4.98% | 5.27% | 1.06 |
| `layout/merge.xsh.rewrite` | 3.53% | 3.71% | 1.05 | 0.97% | 1.15% | 1.18 |
| `codec/inflate.xsh.zlib` | 3.10% | 3.35% | 1.08 | — | — | — |
| `elf/object.xsh.parse` | 2.64% | 2.99% | 1.14 | 0.97% | 0.98% | 1.00 |
| `resolve/gc.xsh.collect` | 2.25% | 2.37% | 1.06 | 4.55% | 4.69% | 1.03 |
| `resolve/symbols.xsh.merge_visibility` | 2.05% | 2.05% | 1.00 | 2.38% | 1.92% | 0.80 |
| `linker/got.xsh.collect` | 0.81% | 0.78% | 0.96 | 4.87% | 4.59% | 0.94 |
| `elf/object.xsh.read_relocation_columns` | 2.09% | 1.85% | 0.89 | — | — | — |
| `resolve/symbols.xsh.duplicates` | 1.71% | 1.33% | 0.78 | 1.08% | 1.27% | 1.18 |
| `codec/inflate.xsh.build` | 1.51% | 1.46% | 0.97 | — | — | — |
| `resolve/symbols.xsh.definition` | 1.09% | 1.20% | 1.11 | — | — | — |
| `linker/versioning.xsh.plain_exports` | — | — | — | 2.49% | 2.60% | 1.05 |
| `version/names.xsh.symbol_key_at` | — | — | — | 1.73% | 1.38% | 0.80 |
| `linker/dynamicout.xsh.scan_objects` | — | — | — | 1.41% | 2.01% | 1.43 |
| `io/inputs.xsh.load_all` | 2.09% | 0.03% | 0.02 | 1.08% | 0.03% | 0.03 |
| `io/inputs.xsh.add_file` (interpreted) | — | 3.25% | — | — | 1.80% | — |

`—` = fewer than 5 gdb stops. **Verdict vs ±20%:** top functions agree. Fixture: every function
with >=28 stops is within ±20% except `io/inputs.xsh.load_all` — which is the interpreted-callee
attribution difference below — and `resolve/symbols.xsh.duplicates` at 0.78 (44 gdb vs 41
profiler stops, z=1.6, sampling noise). Workload 1: all five functions with >=22 stops are within
±20% (`merge_visibility` 0.80 at 22 stops, z=1.0). Mismatches beyond ±20% among the >=5-stop
tables: fixture 32 of 61 functions, 22 with |z|<2; workload 1 9 of 27, 6 with |z|<2. At 5-15
stops the ±20% band is 1-3 stops, smaller than binomial noise (relative SE 1/sqrt(n) = 45% at
5, 26% at 15). Workload 1 functions beyond ±20% in the table above: `symbol_key_at` 0.80
(16 stops, z=0.9), `scan_objects` 1.43 (13, z=-1.3), `relocated` 1.51 (7, z=-1.1), `load_all`
(above); the remaining five are 7-5 stop functions (`apply.operand` 1.36/7, `amd64.signed`
0.39/7 z=2.6, `got.address_of` 0.49/5, `got.key` 0.38/5 z=2.2, `type_mismatches` 0.61/5). Fixture
functions with >=10 stops beyond ±20%: `duplicates` 0.78/44, `admitted` 0.69/23 (z=1.8),
`ehframe.scan` 1.40/15 (z=-1.3), `add_input` 1.29/15, `tlscheck.validate` 0.36/14 (z=4.0, the one
unexplained small-count outlier: 14 gdb stops vs 6 profiler samples here, 0 vs 14 on workload 1),
`unresolved_weak` 0.72/14, `output_name` 0.71/13,
`names.decode` 0.71/13, `read_symbol_columns` 0.53/11 (z=2.1), `place_indices` 0.42/10 (z=2.8),
`address_of` 2.10/10 (z=-2.4) — small-count scatter except `tlscheck.validate`; see the evidence
file for all 61 and 27 rows.

**Systematic differences.** (1) Interpreted callees: `Runtime::call_interpreted` calls
`enter_function(boundary.target)`, so time in interpreted `io/inputs.xsh.add_file`
(compiled=false) is leaf=`add_file` (fixture 3.25%, workload 1 1.80%), while GDB's first compiled
frame on those stacks is caller `io/inputs.xsh.load_all` (gdb 2.09% / 1.08%; profiler load_all
0.03%). (2) `leaf=None` is the interpreted `main` driver (agreement above). (3) Prologue lag (1.3%
of compiled-leaf samples in the 1,000 Hz check). (4) Call-site inlining / code layout differs per
workload (e.g. `symbols.definition` prof 1.01% vs gdb 0.32% on workload 1, whereas fixture gdb
1.09% vs prof 1.20%); GDB only sees non-inlined frames, the profiler counts the guard inside an
inlined body.

**Overhead (plain vs profiled, same binary, alternating 100 Hz pairs).** Fixture 8 pairs
(load 12-26): wall median 2.28 s plain vs 2.44 s profiled (+7.0%; paired wall deltas median
+6.0%, user deltas median +1.9%), user median 2.165 s vs 2.145 s (-0.9%), max RSS 282.9 vs
285.3 MB (+0.8%); excluding two host-stalled profiled runs (dropped 3 and 2, wall 4.90/2.93 s,
2.6/0.6 s stalls) the six quiet pairs are 2.265 vs 2.285 s wall (+0.9%) and 2.140 vs 2.145 s
user (+0.2%). Workload 1 4 pairs: wall median 21.51 s plain vs 23.39 s profiled (+8.7%), user
20.69 vs 22.72 s (+9.8%), max RSS 1,024 vs 1,023 MB (-0.1%); paired user deltas +6.7%, +9.1%,
+13.5%, +24.0% (median +11.3%; pair 4 ran under load 35-69), wall deltas +4.1%, +8.6%, +14.0%,
+14.3%. All runs produced identical output hashes. 100 Hz profiling therefore costs ~1-7% wall on
the 2 s fixture (within noise on quiet pairs) and ~+9-10% wall/user on the 20 s workload-1 link;
consistent with XSH's +6.1% on their fixture.

### Hybrid-execution conformance qualification

The 2026-12-29 owner steering asks for full interpreter-versus-hybrid conformance qualification on
AMD64 and ARM64 on the existing admitted matrix. The lane is `dev/hybrid-score.sh` with
`XLD_LINKER=hybrid` in `dev/lab/ld.sh`: it runs the same `dev/lab/suite.xsh` cases (including the
ladder's `verify.xsh` image check and the two-link byte-identity compare) with the
`native-lex package --hybrid` native-program in place of the interpreter, and ratchets against
`conformance/passing.tsv` exactly as `dev/score.sh` does.

**AMD64 at XSH `351069fe4` (#1806):** the hybrid native-program rebuilt from `package --hybrid
src/main.xsh` (1,352 of 1,459, 33 boundary sites) passes the same matrix: 433/433 dynamic
x86_64, 36/36 ladder native, 36/36 ladder aarch64 emulated, 54/54 static, ratchet no pass lost
(`dev/hybrid-score.sh` with a per-run output path, `0aacd79`; rows in
`evaluation/native/hybrid-conformance-x86_64-3510.tsv` + `.txt`).

**AMD64 (x86_64 host, threadripper), XSH `1f621b3a0` (#1798; hybrid binary 110.8 MB built from the
unchanged `src/main.xsh`: 1,352 of 1,459 functions, 33 boundary sites in 24 functions):**
`XLD_NATIVE_BIN=... XLD_JOBS=12 sh dev/hybrid-score.sh` — 684 rows
(`evaluation/native/hybrid-conformance-x86_64.tsv`, log `.txt`):

- dynamic x86_64 native: **433 of 433**; ladder x86_64 native: **36 of 36**; ladder aarch64
  emulated: **36 of 36**; static x86_64 native: **54 of 54**; `ratchet: no recorded pass was lost,
  0 gained` (exit 0).
- The 8 failing rows and 77 skipped rows are the excluded donor cases (`--run`, hidden-archive,
  lto-llvm-fat, linker-script-provide-hidden, mold-wrapper, no-object-file) that the interpreter
  is excluded from identically.

**ARM64 at XSH `351069fe4` (#1806, the pinned compiler revision):** the aarch64 native-lex
(cross-built in the arm64 `xsh-test` image, cargo target `xld-arm64-target`) packaged the
unchanged linker with `--hybrid`: **1,352 of 1,459 functions, `boundaries: 33 sites in 24
functions`** (same set as x86_64); the aarch64 `native-program` (104,738,136 B) ran the admitted
matrix on the arm64 lab image `xld-lab:164cb92e1a3da0b0` under `DOCKER_CONTEXT=ctrs`
(`dev/hybrid-score.sh`, jobs 4):
`evaluation/native/hybrid-conformance-aarch64.tsv` (628 rows) + `.txt`:
- dynamic aarch64 native: **395 of 395**; ladder aarch64 native: **36 of 36**; ladder x86_64
  emulated: **36 of 36**; static aarch64 native: **46 of 46**; `ratchet: no recorded pass was
  lost, 0 gained` (exit 0).
- the 10 failing and 67 skipped rows are the excluded donor cases (`--run`, hidden-archive,
  lto-llvm-fat, mold-wrapper, no-object-file, and the aarch64-only bti-plt / long-thunk /
  thunk-landing-pad oracle scripts) that the interpreter is excluded from identically.

**Pin state:** the coarser qualification at `1f621b3a0` used a worktree-built hybrid binary and
`xld-lab:6c7a4a6bddd3b2da`/`20f569cce2034fb5`; the board here (x86_64 at `351069fe4` and ARM64 at
`351069fe4`) is at the pinned compiler revision in the pinned lab image.

## Whole-program build gate (`evaluation/native/wholeprogram.sh`)

Several XSH translator improvements raised nominal coverage but emitted Rust that failed borrow
checking (frame/call borrow errors in `rt` helper arguments, slice-expression temporaries), so
the generated whole-program build is a downstream acceptance check, owned by the XSH compiler
team: `evaluation/native/wholeprogram.sh` packages the unchanged xld linker with
`native-lex package src/main.xsh`, builds `native-program` from the generated `compiled.rs`
(failing on any rustc error and printing the first `error` lines), and, when the x86_64 runtime
fixture objects are present, runs one alternating interpreter/native round and checks that the
two outputs have the same SHA-256. It reuses the existing harness (`dev/runtime-fixture`,
`evaluation/native/bench.xsh`) and runs outside the correctness gates. Inputs are environment
variables: `XSH_REPO`, `XSH_REF` (default `origin/master`), `XLD_REPO`, `GATE_IMAGE` (an
`xsh-test` image; optional `GATE_RUN_IMAGE` for the fixture run when the build image lacks
`xsh`), `GATE_TARGET` (cargo target cache) and `GATE_WORK`. Exit 0 means the generated program
compiles and its output matches the interpreter; anything else is a failure that names the first
rustc errors.

**Gate at XSH `dab860e79` (the pin):** default translation — `native-lex package` 1,270 of 1,459
functions, `native-program` compiles (109,828,048 bytes), fixture interpreter 32.4 s user against
native 7.9 s user, output SHA `e710c9c1…` identical, `native-gate: OK`. Hybrid — `package
--hybrid` 1,352 of 1,459 functions (33 boundary sites in 24 functions), `native-program`
compiles, fixture hybrid native 6.85 / 6.74 s user against interpreter 49.77 / 46.67 s (load
19.5-25.9), output SHA identical. At `1f621b3a0` (#1798) the default set is the same 1,270 and
the hybrid set the same 1,352, native-program builds both ways. **At `351069fe4` (#1806; the
generated-code change's key guard): default gate OK (1,270 fns, 109,446,768 B) and hybrid gate OK
(`GATE_HYBRID=1`: 1,352 fns, 33 sites in 24 functions, 110,681,200 B, fixture interpreter
32.2 s user vs hybrid native 1.76 s user, SHA identical).** The gate is re-run on every new
master via the lane's `chain.sh`.

## Native code quality: Rust parity kernels (`evaluation/native/quality/`)

Coverage alone does not bound speed: at ~68% profile-weighted coverage the native linker is
~2.3-2.5x faster than the interpreter, while competing linkers are orders of magnitude faster
still. The quality lane compares compiled XSH kernels with equivalently written Rust on the
same algorithms, representations and inputs:

- `kernels.xsh`: `search` (binary search over a `List[Int]` like `layout/merge.locate`),
  `adler` (Adler-32 over `Bytes` like `codec/adler32.compute`), `wordmix` (xorshift over 64-bit
  ints like `debug/words`), `listsum` (indexed `List[Int]` loop).
- `parity.rs`: the same four functions in Rust (`Vec<i64>`, `&[u8]`, `u64`), built with
  `rustc -O` for the same target (`x86_64-unknown-linux-musl`, static).
- `run.xsh`: runs the `native-lex package` build of `kernels.xsh` against `parity`, alternating
  rounds, and writes `native-quality-<kernel>.tsv` with wall/user/system ms, max RSS and the
  printed checksum (which must agree between the two engines).
