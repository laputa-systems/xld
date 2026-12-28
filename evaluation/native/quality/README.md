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
