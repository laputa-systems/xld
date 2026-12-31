# Native code quality: Rust parity kernels

Coverage says how much of the program compiles; it does not say how fast the compiled code runs.
This lane compares compiled XSH kernels with equivalent Rust implementations on the same
algorithms, representations and inputs, to attribute the residual overhead between translator
coverage limits and execution-efficiency limits. Findings go to the XSH native-compiler campaign;
no competing compiler lives here.

Files: `kernels.xsh` (six kernels), `parity.rs` (the same six in Rust: `Vec<i64>`, `&[u8]`,
`u64`), `run.xsh` (alternating rounds of interpreter, `native-lex package` build, Rust, with
checksum agreement), `results/<kernel>-<target>.tsv` (raw rows).

Permanent ratchet: `conformance/quality.tsv` records the medians; `dev/quality.sh` (`make quality`)
rebuilds the native-program at `XSH_REPO`'s `XSH_REF`, runs the six kernels in the lab and gates
through `dev/quality-report.xsh` (exit status, checksum agreement and the baseline, workload count,
native user CPU within 1.6x plus 2 ms); `make quality-record` rewrites the baseline and the raw
rows here. See `docs/performance.md` ("Native code-quality ratchet").

## Quiet-window baseline (XSH `ed6672896`, xld `684c94c`, threadripper load 4-6)

The ratchet baseline is recorded in a quiet window so its absolute user-CPU numbers are usable.
`dev/quality.sh --record` at XSH `ed6672896` (#1774/#1775/#1776/#1781/#1782/#1783 in; kernels
still 9 of 10 compiled, `main` refused for the captured variable `args` and `StmtPrint`;
`parity` built in the xsh-test image with `-C linker=clang`), 3 alternating rounds, load 4.0-5.9:

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| `search` | 4,370 ms | 102 ms | 4 ms | 43x | 26x |
| `adler` | 560 ms | 39 ms | < 1 ms | 14x | >= 50x |
| `wordmix` | 1,323 ms | 4 ms | 1 ms | 331x | ~4x (1 ms granularity) |
| `listsum` | 80 ms | 4 ms | < 1 ms | 20x | >= 10x |
| `elfread` | 2,565 ms | 41 ms | < 1 ms | 63x | >= 40x |
| `merge` | 5,622 ms | 78 ms | 4 ms | 72x | 20x |

The ratios are the load-independent part: against the earlier loaded run at 2797fea74 (load
30-50: search 9,646/235/9 ms, adler 1,168/84/<1, wordmix 3,041/12/1, listsum 164/10/<1,
elfread 5,617/98/2, merge 12,730/236/9) both columns fell together (~2.2-2.6x) with the host
load and the native/Rust ratio is unchanged (search 26x, merge 26x -> 20x, wordmix ~12x -> 4x
at 1 ms granularity) — no measured codegen movement yet at ed6672896, so the ratchet now
reports `native_vs_baseline` per kernel against this quiet baseline and the bound is 1.6x plus
2 ms to absorb host-load differences; read the interpreter column as the load signal.

## First codegen lane measured: XSH #1792 (`perf/codegen-quality`, merged as `93c3c8301`)

PR #1792 inlined hot typed-op runtime helpers (R/V accessors, checked arithmetic, word ops,
poll chain, enter/leave_call, dense-list `len`/`at`), made checkpoint/fault spans lazy, borrowed
the while-loop call span lazily and inlined fixed-width `bytes.read_le`/`be`. `sh dev/quality.sh`
against the branch head `659dc0a8c` on threadripper x86_64 (3 alternating rounds, load
16.9-23.9 — not quiet: the interpreter column ran 5-36% above the quiet baseline, so the table
gives raw and interpreter-normalised deltas; the worker's arm64 relative numbers were search
1.93x, merge 1.96x, elfread 1.19x, adler 1.10x, wordmix/listsum 1.05x):

| kernel | baseline native (ed6672896) | PR #1792 native | raw delta | interpreter delta | normalised |
| --- | ---: | ---: | ---: | ---: | ---: |
| `search` | 102 ms | 65 ms | -36.2% | +5.5% | ~1.66x |
| `adler` | 39 ms | 34 ms | -12.7% | +17% | ~1.35x |
| `wordmix` | 4 ms | 4 ms | 0% | +15% | ~1.13x (1 ms granularity) |
| `listsum` | 4 ms | 3 ms | -24.9% | +21% | ~1.6x (1 ms floor) |
| `elfread` | 41 ms | 45 ms | +9.8% | +26% | ~1.15x |
| `merge` | 78 ms | 59 ms | -24.3% | +36% | ~1.79x |

All checksums agreed across engines, rounds and the baseline; `ratchet: x86_64 no regression`
(the ratchet printed `search native user CPU shrank from 102 to 65 ms` and `merge ... 78 to
59 ms`). Native/Rust after the PR: search 16x (was 26x), merge 12x (was 20x), elfread 45x.
The fixed-count totals include the interpreted `main` setup (~9 ms small kernels, ~30 ms
bytes kernels on arm64), which is why the larger-count slopes below show the compute gains
more clearly. `evaluation/native/quality/slopes.xsh` runs alternating base-native,
candidate-native and Rust at a larger count; building the baseline (`ed6672896`) and candidate
(`659dc0a8c`) kernel binaries and running it at load 41-47 (3 rounds, medians of user_ms,
checksums identical across the three engines):

| kernel | count | base native | PR #1792 native | Rust | speedup | candidate / Rust |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 5,000,000 | 1,064 ms | 591 ms | 56 ms | 1.80x | 10.6x |
| `adler` | 300 | 290 ms | 134 ms | < 1 ms | 2.16x | >= 50x |
| `wordmix` | 50,000,000 | 435 ms | 160 ms | 94 ms | 2.72x | 1.7x |
| `listsum` | 100,000 | 507 ms | 236 ms | 13 ms | 2.15x | 18.2x |
| `elfread` | 5,000,000 | 258 ms | 129 ms | 10 ms | 2.00x | 12.9x |
| `merge` | 50,000 | 1,051 ms | 559 ms | 44 ms | 1.88x | 12.7x |

Before the lane the same slopes were search ~19x, merge ~24x, elfread ~26x, listsum ~39x and
wordmix ~4.6x from Rust; after it they are 1.7x (wordmix) to 18x (listsum). The whole-program
xld gate at the PR head also passed (1,220 functions, `native-program` compiles, fixture output
SHA identical). The ratchet baseline in `conformance/quality.tsv` stays the quiet `ed6672896`
record until the next pin release carries the codegen lane. Raw slope rows: `slopes/<kernel>.tsv`;
the fixed-count PR #1792 run rows are kept in the PR evidence.

## Baseline re-recorded at pin `release-93c3c8301` (xld `ced3add`, threadripper load 7.3-8.6)

`dev/quality.sh --record` at XSH `93c3c8301` (the pin: the ed6672896 translator plus the #1792
codegen lane) with the `xld-lab:6c7a4a6bddd3b2da` image; kernels 9 of 10 compiled; 3 alternating
rounds, per-kernel load 7.3-8.6 (`results/<kernel>-x86_64.tsv`):

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust | vs ed6672896 native |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 5,227 ms | 76 ms | 5 ms | 69x | 15x | -25% |
| `adler` | 678 ms | 39 ms | < 1 ms | 17x | >= 50x | 0% |
| `wordmix` | 1,578 ms | 5 ms | 1 ms | 316x | ~5x | +25% (1 ms) |
| `listsum` | 112 ms | 4 ms | < 1 ms | 28x | >= 10x | 0% |
| `elfread` | 3,451 ms | 47 ms | 1 ms | 73x | 47x | +15% |
| `merge` | 7,888 ms | 60 ms | 6 ms | 131x | 10x | -23% |

The interpreter column ran 20-40% above the ed6672896 quiet record (load 4-6 then, 7.3-8.6 now;
an earlier attempt at load 18-26 gave search 5,560/82 ms and merge 7,946/59 ms, so the large
kernels move with host load in both columns). What changed with the codegen lane is the
native/Rust ratio: search 26x -> 15x, merge 20x -> 10x (adler, elfread, listsum and wordmix also
improved; the slopes table above gives the load-robust A/B, 1.80x-2.72x). The stored baseline is
this run; the bound stays 1.6x plus 2 ms, so a quieter-window re-record would move the
interpreter column and leave the native values comparable within noise.

## Codegen round 2 measured: XSH #1798 (master `1f621b3a0`, xld `259f52d`, threadripper load 13.3-18.9)

#1798 adds a poll/poll_while fast path (a per-Runtime byte caches the evaluator's local quiet
condition behind the same SeqCst primary-signal load, slow path otherwise), boxes `Exit` so
`Result<T, Exit>` returns in registers, hoists `IntList` views and lengths for read-only params,
dense-first `list_int_at`/`get_int`, and a `CallSite` parameter for while-loop functions.
`dev/quality.sh --rounds 3` at `1f621b3a0` across the pin `93c3c8301` baseline (per-kernel load
13.3-18.9; interpreter column 3-9% below the baseline's, so comparable):

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust | vs baseline native |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 4,902 ms | **15 ms** | 4 ms | 327x | **4x** | **-80.2%** |
| `adler` | 651 ms | 35 ms | < 1 ms | 19x | >= 50x | -10.2% |
| `wordmix` | 1,524 ms | 5 ms | 1 ms | 305x | 5x | 0% |
| `listsum` | 107 ms | 4 ms | < 1 ms | 27x | >= 10x | 0% |
| `elfread` | 2,709 ms | **34 ms** | 1 ms | 80x | 34x | -27.6% |
| `merge` | 7,110 ms | **15 ms** | 5 ms | 474x | **3x** | **-74.9%** |

Checksums identical across engines, rounds and baseline; `ratchet: x86_64 no regression`
(`search` 76 -> 15 ms, `elfread` 47 -> 34 ms, `merge` 60 -> 15 ms). The worker's arm64
verification-profile medians (setup-subtracted, base `5f61f6097`): search 1.54x, listsum 2.18x,
merge 1.93x, adler 1.49x, elfread 1.45x, wordmix 1.01x; branch/Rust 1.73x search, 2.59x
listsum, 2.76x merge, 2.98x elfread, 1.02x wordmix. On the whole hybrid link at the
hybrid link at this master the fixture ratio over the interpreter is unchanged (7.27x vs 7.28x
user CPU: native 6.85/6.74 s against interpreter 49.77/46.67 s at load 19.5-25.9; boundary
`calls=10254 ns=6.45/6.14 s interpreted_calls=2531 interpreted_ns=0.38/0.15 s`, output SHA
identical) — the 6.1-6.4 s inclusive inside interpreter->native calls, not the six kernels, is
what a hybrid self-profile must attribute.

Larger-count slopes A/B for #1798 (`slopes.xsh`, base kernels built at `5f61f6097`, candidate
at `1f621b3a0`, Rust parity, 3 alternating rounds, medians of user_ms, checksums identical
across the three engines; threadripper load 20.4-22.1; rows in `slopes-1f62/`):

| kernel | count | base native (5f61f6097) | #1798 native (1f621b3a0) | Rust | speedup | candidate / Rust |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 5,000,000 | 343 ms | **66 ms** | 24 ms | **5.20x** | **2.8x** |
| `merge` | 50,000 | 243 ms | **63 ms** | 27 ms | **3.86x** | **2.3x** |
| `listsum` | 100,000 | 97 ms | **34 ms** | 9 ms | **2.85x** | 3.8x |
| `adler` | 300 | 58 ms | 43 ms | < 1 ms | 1.35x | >= 50x |
| `elfread` | 5,000,000 | 58 ms | 47 ms | 4 ms | 1.23x | 11.8x |
| `wordmix` | 50,000,000 | 77 ms | 72 ms | 68 ms | 1.07x | 1.1x |

The candidate/Rust gap after #1798 is 1.1x (wordmix), 2.3x (merge), 2.8x (search), 3.8x
(listsum), 11.8x (elfread) — against 1.7x, 12.7x, 10.6x, 18.2x, 12.9x after #1792 on the earlier
base. The load-robust picture agrees with the ratchet: search, merge and listsum are now within
2-4x of Rust; byte scanning (`adler`, `elfread`) is the largest remaining gap.

## Baseline re-recorded at pin `release-dab860e79` (xld `8286884`, threadripper load 14.1-25.1)

`dev/quality.sh --record` at XSH `dab860e79` (the pin: #1793 hybrid toolchain + #1796 translator
leaves; default translation) with the `xld-lab:20f569cce2034fb5` image; kernels 9 of 10 compiled;
3 alternating rounds, per-kernel load 14.1-25.1 (`results/<kernel>-x86_64.tsv`):

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust | vs 93c3c8301 native |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 4,599 ms | 67 ms | 3 ms | 69x | 22x | -12% |
| `adler` | 595 ms | 33 ms | < 1 ms | 18x | >= 50x | -15% |
| `wordmix` | 1,365 ms | 4 ms | 1 ms | 341x | ~4x | -20% |
| `listsum` | 87 ms | 3 ms | < 1 ms | 29x | >= 10x | -25% |
| `elfread` | 2,549 ms | 33 ms | 1 ms | 77x | 33x | -30% |
| `merge` | 5,958 ms | 47 ms | 4 ms | 127x | 12x | -22% |

The interpreter column ran 6-28% below the 93c3c8301 record (host load 14-25 vs 7-9 then, but on
this run the interpreter column is lower; the native values also fell 12-30%). The stored
baseline is this run; the bound stays 1.6x plus 2 ms. #1798's much larger ratchet/slope gains
(search 76->15 ms, merge 60->15 ms) are recorded in the section above and will be the baseline
once a pin release carries #1798.

## Codegen round 3 measured: XSH #1806 (master `351069fe4`, xld `11e2388`, threadripper load 18.3-32.3)

#1806 adds `Shape::field_list_store` (`record.field[i] = v` updates the field's list inside the
record; in place when uniquely owned, COW kept when a snapshot shares the list) and
`Runtime::bytes_with_handover` (`slot = bytes.with_bytes(slot, offset, patch) ?? slot` moves the
slot's bytes out and patches in place when sole owner; shared copies; out-of-range restores).

`dev/quality.sh --rounds 3` at `351069fe4` against the `dab860e79` pin baseline (per-kernel load
18.3-32.3; interpreter column +30-55% above the baseline on this busy host, so only the
normalised direction is meaningful):

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust | vs baseline raw | normalised |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `search` | 6,356 ms | **20 ms** | 6 ms | 318x | **3x** | **-70.1%** | ~-78% |
| `adler` | 800 ms | 44 ms | < 1 ms | 18x | >= 50x | +33.3% | ~0% |
| `wordmix` | 2,124 ms | 5 ms | 2 ms | 425x | 3x | +25.0% | ~-20% |
| `listsum` | 113 ms | 3 ms | < 1 ms | 38x | >= 10x | 0% | 0% |
| `elfread` | 3,577 ms | 43 ms | 1 ms | 83x | 43x | +30.3% | ~-7% |
| `merge` | 8,073 ms | **18 ms** | 6 ms | 449x | **3x** | **-61.6%** | ~-72% |

Checksums identical across engines, rounds and baseline; `ratchet: x86_64 no regression`
(`search` 67 -> 20 ms, `merge` 47 -> 18 ms). Note `adler`/`elfread`/`wordmix` rose by about the
same ratio as the interpreter column (host load), so they are flat once normalised.

Larger-count slopes A/B (`slopes.xsh`, base kernels at `1f621b3a0`, candidate at `351069fe4`,
Rust parity; 3 alternating rounds; load 17.6-18.3; rows in `slopes-3510/`): candidate equals
base on all six (0.98-1.01x) — no regression; candidate/Rust: wordmix 1.0x, merge 2.4x,
search 2.6x, listsum 3.7x, elfread 9.3x, adler >= 50x.

## Baseline re-recorded at pin `release-351069fe4` (#1806 codegen round 3; xld `34a771f`, threadripper load 11.7-23.3)

`dev/quality.sh --record` at XSH `351069fe4` (the pin: #1798 + #1806 codegen rounds 2-3, #1796,
#1800, #1803) with the `xld-lab:164cb92e1a3da0b0` image; kernels 9 of 10 compiled; 3 alternating
rounds, per-kernel load 11.7-23.3 (`results/<kernel>-x86_64.tsv`):

| kernel | interpreter | xsh-native | Rust | interp / native | native / Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| `search` | 4,380 ms | **11 ms** | 4 ms | 398x | **2.8x** |
| `adler` | 585 ms | 31 ms | < 1 ms | 19x | >= 50x |
| `wordmix` | 1,316 ms | 4 ms | 1 ms | 329x | ~4x |
| `listsum` | 84 ms | 2 ms | < 1 ms | 42x | >= 10x |
| `elfread` | 2,557 ms | 32 ms | 1 ms | 80x | 32x |
| `merge` | 6,270 ms | **14 ms** | 5 ms | 448x | **2.8x** |

Native/Rust is now 2.8x (search, merge), ~4x (wordmix), 32x (elfread), >= 50x (adler) — the
round-2/3 codegen lanes cut search 76 -> 11 ms and merge 60 -> 14 ms since the 93c3c8301 record.
The larger-count slopes A/B for #1806 (`slopes-3510/`) show no regression against `1f621b3a0`
(0.98-1.01x on all six).

## Setup
## Setup

- xld `168df35` (unchanged source), XSH master `2797fea74` (translator same as `54171c8ed`),
  `xld-lab:933e2970f881ea6a` image on threadripper (x86_64).
- `native-lex-master package evaluation/native/quality/kernels.xsh`: **9 of 10 functions
  compiled** (`main` is refused for the captured variable `args` and `StmtPrint`); the six
  kernels and their helpers (`locate`, `u64`, `adler`, `search`, `elfread`, `merge`, `wordmix`,
  `listsum`, `adler_loop`) are native.
- `parity` built with `rustc -O --target x86_64-unknown-linux-musl` (rustc 1.100.0, static-pie).
- Each kernel: 3 alternating rounds (interpreter, xsh-native, rust; reversed in even rounds),
  host load 30-50 on threadripper, so user CPU time is used. All printed checksums agreed across
  the three engines (`results/<kernel>-x86_64.tsv`).

## Results at `2797fea74` (median user CPU; x86_64 threadripper)

| kernel | work | interpreter | xsh-native | Rust | interp / native | native / Rust |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `search` | 1M `locate` calls (binary search over 256-int `List[Int]`) | 9,646 ms (9.6 us/call) | 235 ms (235 ns/call) | 9 ms (9 ns/call) | 41x | 26x |
| `adler` | 30 x 64 KiB Adler-32 over `Bytes` | 1,168 ms (594 ns/byte) | 84 ms (43 ns/byte) | < 1 ms (< 0.5 ns/byte) | 14x | >= 50x |
| `wordmix` | 1M iterations, 64-bit xorshift (`word_shl`/`word_shr`/`word_xor`) | 3,041 ms (3.0 us/iter) | 12 ms (12 ns/iter) | 1 ms (1 ns/iter) | 253x | ~10x* |
| `listsum` | 1,000 x 256 indexed `List[Int]` reads | 164 ms (640 ns/elem) | 10 ms (39 ns/elem) | < 1 ms (< 4 ns/elem) | 16x | >= 10x* |
| `elfread` | 1M bounds-checked little-endian u64 reads (`bytes.read_le`) | 5,617 ms (5.6 us/read) | 98 ms (98 ns/read) | 2 ms (2 ns/read) | 57x | 49x |
| `merge` | 10,000 sorted merges of two 256-int lists (dedupe/compaction) | 12,730 ms (2.5 us/element) | 236 ms (46 ns/element) | 9 ms (1.8 ns/element) | 54x | 26x |

\* At 1M iterations / 1,000 passes the native binary's ~7-20 ms startup dominates the Rust
column (Rust finishes under the 1 ms timer granularity); larger-count one-offs give the slopes:
`wordmix` 100M iterations native 0.25-0.33 s (~2.5-3.3 ns/iter) against Rust 0.15-0.25 s
(~1.5-2.5 ns/iter) — about **1.3-1.5x from Rust**, the closest kernel; `listsum` 100,000 passes
native 0.22-0.25 s (~9.5 ns/element) against Rust 1M passes 0.11 s (~0.43 ns/element) — about
**22x**; `adler` slope 0.58 ms per 64 KiB call (8.8 ns/byte) at load 13 versus 43 ns/byte in
this loaded run, so per-byte numbers move ~5x with host contention while the Rust side (< 0.5
ns/byte) does not.

Native execution is 14-253x faster than the interpreter on these kernels, but 1.3-50x slower
than Rust with identical algorithms. The closest to Rust is the word-operation loop
(`wordmix`: ~1.3-1.5x); the furthest are the byte loop (`adler`), the binary search and the
field reader (~25-50x).

Earlier runs at `9ea4cafc2`/`54171c8ed` (four kernels) showed the same picture: `search`
~40 us interp / ~155 ns native / ~6 ns Rust; `adler` 391 / 8.8 / <1 ns/byte; `wordmix` 1.69 us
/ ~2.8 ns / ~1.5-2.5 ns; `listsum` 426 / 9.5 / 0.44 ns/element.

## Where the residual goes (from the generated code)

`kernels-compiled.rs` shows the shape of every compiled function:

- **Every integer operation is a runtime call returning `Result` with a source span.** `locate`
  compiles to `while (rt.sub(s5, s4, At(0, 702, 712))? > 1) { rt.poll_while(At(...))?; let mut s6
  = rt.div(rt.add(s4, s5, At(...))?, 2, At(...))?; if (rt.list_at(s0, s6, At(...))?.int() <= s2)
  ... }`. `rt.add`/`sub`/`mul`/`div`/`rem`/`word_shl`/`word_shr` are out-of-line calls with an
  `At(file, start, end)` position argument and a `?` on a `Result`; Rust uses plain `i64`
  arithmetic. At ~4-7 ns per runtime call (adler: 3 `rt.add` + 1 `rt.poll` per byte = 27.5
  ns/byte; listsum: ~19.5 ns/iter over ~6 calls) this is the dominant cost in every kernel.
- **`rt.poll` / `rt.poll_while(At(...))` on every loop iteration** (preemption check), also as a
  call with a position, in pure loops that cannot block.
- **Container access is a runtime call plus unboxing**: `rt.list_at(s0, i, At(...))?.int()` —
  bounds check, `V` enum return, `.int()` unbox — per element read instead of a direct load.
- **Call sites go through `rt.enter_call(id, At(...))` / `rt.leave_call(prior)`** (depth
  tracking); `search` pays this 1,000,000 times calling `locate`.
- **`R<'_>` borrows and `V` boxing at calls**: arguments are passed as `R<'_>` (`s0: R<'_>`), and
  `.borrow()`/`.clone()` appear where a record or list crosses a call.
- Word operations (`rt.word_shl`, `rt.word_shr`, `s3 ^ ...`) are the closest to Rust (5x): the
  compiler emits direct `^` and only the shift helpers remain as calls, so the inlining of those
  helpers is nearly free.

## Suggested directions for the XSH native compiler (generic)

1. Make checked arithmetic inline fast paths: small `#[inline(always)]` wrappers that branch to a
   cold out-of-line error constructor carrying the `At` position, so the position only
   materializes on overflow and LLVM can fold `add/sub/mul/div` to instructions.
2. Elide or inline `rt.poll`/`rt.poll_while` where the loop body is pure (no calls, no
   allocations, bounded trip count) or make the check an inline relaxed atomic load.
3. Inline `rt.list_at`'s fast path (slice index + bounds branch, returning the `V` by value) and
   specialize `.int()` on a known-Int element type so it is a field read, not a call.
4. Lower `enter_call`/`leave_call` to an inline depth counter (or drop it for leaf/callee-known
   calls) — 1 call site in a 1M-iteration loop should cost ~1-2 instructions.
5. Keep `V` unboxed in locals of known type: `let mut s3 = (0_i64)` suggests locals already
   carry i64; the cost is the runtime calls and `Result` wrapping, not boxing.
