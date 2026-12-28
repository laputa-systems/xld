# Native code quality: Rust parity kernels

Coverage says how much of the program compiles; it does not say how fast the compiled code runs.
This lane compares compiled XSH kernels with equivalent Rust implementations on the same
algorithms, representations and inputs, to attribute the residual overhead between translator
coverage limits and execution-efficiency limits. Findings go to the XSH native-compiler campaign;
no competing compiler lives here.

Files: `kernels.xsh` (four kernels), `parity.rs` (the same four in Rust: `Vec<i64>`, `&[u8]`,
`u64`), `run.xsh` (alternating rounds of interpreter, `native-lex package` build, Rust, with
checksum agreement), `results/<kernel>-<target>.tsv` (raw rows).

## Setup

- xld `4d64bc4` (unchanged source), XSH master `9ea4cafc2` (same translator as `c24530c4f`),
  `xld-lab:933e2970f881ea6a` image on threadripper (x86_64).
- `native-lex-master package evaluation/native/quality/kernels.xsh`: **6 of 7 functions
  compiled** (`main` is refused: the captured variable `args`, `StmtPrint`). The four kernels
  and their bodies are native.
- `parity` built with `rustc -O --target x86_64-unknown-linux-musl` (rustc 1.100.0, static-pie).
- Each kernel: 3 alternating rounds; threads on the host were busy (load 29-50), so user CPU time
  is used for the ratios. All printed checksums agreed across interpreter, xsh-native and Rust.

## Results (x86_64 threadripper, load 29-50, so user CPU time and marginal slopes)

Small-count 3-round runs (`results/<kernel>-x86_64.tsv`; all checksums identical across
interpreter, xsh-native and Rust) plus larger-count one-off slopes (`search 0/1M/2M`,
`adler 1/3000`, `listsum 0/100000`, `wordmix 100M`) that separate the ~7-20 ms native startup
from per-iteration cost:

| kernel | work | interpreter | xsh-native | Rust | per-unit interp / native | native / Rust |
| --- | --- | ---: | ---: | ---: | --- | ---: |
| `search` | 1M `locate` calls (binary search, 256-int `List[Int]`) | 6,060 ms | 140 ms (startup 7 ms; slope ~150-160 ns/call) | 6 ms (~6 ns/call) | 43x (~40 us vs ~155 ns per call) | ~25x |
| `adler` | 64 KiB buffer, Adler-32 (`adler32.compute` shape) | 769 ms for 30 (391 ns/byte) | 54 ms for 30; slope 0.58 ms/call (8.8 ns/byte) | < 1 ms for 30 (loop likely hoisted: constant input) | 14x (~40x on slope) | >= 50x |
| `wordmix` | 1M iterations, 64-bit xorshift (`word_shl`/`word_shr`/`word_xor`) | 1,687 ms (1.69 us/iter) | 5 ms (100M: 0.25-0.33 s, ~2.8 ns/iter) | 1 ms (100M: 0.15-0.25 s, ~1.5-2.5 ns/iter) | 337x | ~1.3-1.5x |
| `listsum` | 256-element indexed `List[Int]` loop | 109 ms for 1000 (426 ns/iter) | 5 ms for 1000 (100k: 0.25 s, ~9.5 ns/element) | < 1 ms (1M passes: 0.11 s, ~0.44 ns/element) | 22x | ~22x |

Native execution is 14-337x faster than the interpreter on these kernels, but still 1.3-25x
(and up to >=50x on the byte loop) slower than Rust with identical algorithms. The closest to
Rust is the word-operation loop (`wordmix`: ~2.8 ns/iter against ~1.5-2.5 ns/iter), the
furthest are the byte loop (`adler`: 8.8 ns/byte) and the binary search (~155 ns/call against
~6 ns).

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
