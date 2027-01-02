# xld campaign: own native link editing

## Decision and scope

Implement mold's ELF link-editor architecture in XSH with a typed library as the primary interface and a thin GNU ld-compatible CLI. This is an independent product, not a shell wrapper or a literal line-by-line translation. Donor/reference: mold v3.1.0 at 8293c8b8f50c0fddb35cfb02ec1af445732841c0 (MIT; retain notices for adaptations). No rolling upstream baseline. The donor has common/, elf/, macho/, coff/, arch/, cli/, tests/; start with ELF64 little endian only. Its Rust ELF driver uses pass ordering, parallel input parsing, symbol resolution, COMDAT, reachability, relocation/layout and disjoint output ranges. Preserve semantics, not process-global thread pool, process exit, leak-based lifetime model, or all supported targets. mold 3.1.0 has beta Mach-O/COFF; defer COFF indefinitely and Mach-O until ELF product qualifies. macOS arm64 can develop and cross-link ELF now; native ELF execution on Linux required for release qualification.

Host and output are independent dimensions:
- Linux amd64/arm64 musl-hosted XSH first; output ELF amd64/arm64 with explicit musl sysroots. macOS arm64 XSH host cross-links same ELF objects; native macOS host cannot qualify ELF execution.
- crabc-targeted outputs use an explicitly locked installed sysroot, never a guessed loader path or host library. crabc-hosted XSH is a separate downstream runtime/allocator qualification. No glibc product. crabc's current native x86-64 product is unqualified and AArch64 native loader work is paused; preserve its owner policy, do not resume it or claim support by fiat. A missing crabc product blocks that cell, not ELF/musl work.
- Long-term Laputa static PIE default, hardened dynamic PIE/DSO where required; no global linker substitution. Native Mach-O arm64 follows as an opt-in milestone, with separate SDK/ABI, code signing, dyld and runtime gates. No Windows, 32-bit, big endian, glibc, legacy CPU-specific build as routine CI, kernel-wide GNU script parity or in-house compiler as first-phase scope. Kernel/boot linker scripts are a later separately admitted campaign, not implied by userspace success.

## Architecture and ownership

`architecture.md` describes the code as it is; this section gives the target. Use dense integer indices, checked arithmetic, immutable input buffers/views where available, ordered stable indices, per-invocation context and explicit phase results. Avoid per-byte boxed lists and giant nested dynamic records; no raw host pointers exposed. Separate I/O effects from pure layout and resolution. Do not convert arbitrary ELF byte strings into lossy Unicode.

| Module | Responsibility and donor anchors |
| --- | --- |
| src/contracts/ | Target, LinkRequest, InputSpec, Sysroot, policy, limits, diagnostics, receipts, typed IDs; coordinator only |
| src/io/ | bounded file reads, response files, archives, atomic output; common/{archive_file,mapped_file,output_file,response_file}.rs |
| src/elf/ | validated ELF headers/sections/symbols/RELA/groups/notes; elf/{elf,reader,input_files,input_sections}.rs |
| src/resolve/ | global symbols, weak/common/strong, archive selection, COMDAT and reachability; elf/{symbol,passes,gc_sections}.rs |
| src/layout/ | chunks, deterministic alignment, sections, segments, permissions, offsets; common/layout.rs, elf/chunks/ |
| src/reloc/amd64/ | amd64 relocations, checked ranges, relaxations; elf/arch/ and arch/elf-x86_64 |
| src/reloc/arm64/ | arm64 relocation pairs, thunks, alignment, TLS, GNU properties; elf/arch/ and arch/elf-arm64 |
| src/emit/ | ELF serialization and build-id, disjoint writes, independent verification |
| src/dynamic/ | GOT/PLT, dynamic tables, symbol versions, TLS, hash tables, RELRO; elf/{tls,passes,chunks}.rs |
| src/scripts/ | bounded linker script/version-script subset, expression evaluator; elf/linker_script.rs |
| src/cli/ | argv/response compatibility adapter, stable errors, no hidden subprocess; elf/cmdline.rs |
| src/link.xsh | one canonical pass pipeline and public entry point; coordinator owns |

One typed request contains target, ordered input objects/archives/search paths, output kind, explicit sysroot, entry, feature and hardening policy, worker/memory limits. Return LinkResult or typed diagnostics including input, section/symbol/offset, relocation kind and stable error code. LinkPlan is an inspectable ordered phase/selected-input/layout result; write only after validating complete output plan. LinkReceipt records engine/runtime/sysroot/input/option digests, selected archive members, dependency closure, output digest, phase metrics and hardening. Exact public signatures are established by bootstrap, not guessed here. Reentrant links must not chdir, mutate global process state, call exit or use shared unsafe scratch. CLI and in-process path produce same results for same normalized request. Default CLI honors admitted driver flags; reject unknown correctness-affecting options rather than ignoring them. No silent fallback.

Existing substrate to inspect/reuse before writing: XSH src/modules/bytes.rs, fs.rs and fs/ (positioned I/O at pinned revision), archive/, src/modules/elf.rs (inspection, not an engine), core/stdlib, xsht API. Buildlib src/buildlib/xsh/{elf_file,image_bytes,macho_file,c_build,targets,tool_lock,tool_install,task_runner}.xsh. Buildlib elf_file.xsh already parses output program headers and hardening in XSH; reuse as external cross-check or consolidate generic byte primitives with ownership approval, not duplicate a third inspector. XSH native elf inspection is also a cross-check. Potential substrate gaps: unsigned checked arithmetic/bit operations, zero-copy immutable byte ranges, bounded mutable byte builders/positioned writes, compact typed arrays, symbol interning, deterministic parallel reductions and allocator telemetry. Verify exact capabilities and profile before proposing generic enhancements; do not smuggle entire linker into Rust. First vertical slice may use simple bounded byte arrays and serial execution.

## Units and gates

Open work is in [typed tickets](../work/tickets/); owner holds are in [decisions](../work/decisions/). `conformance/units.tsv` and `conformance/briefs.md` retain accepted and landed historical evidence, not a queue.

- `static-gate`: every ladder and static case passes natively on both processors, with the same bytes from every host.
- `dynamic-gate`: every counted case passes natively on both processors.
- The Crabc, Buildlib, canary, self-hosting and Mach-O holds are in [XLD-1](../work/tickets/XLD-1.json).

## Integration and bootstrap independence

Buildlib already has typed CTarget/MakeTask, CProgram/CSharedLibrary, link argv stamps and BUILD_EPOCH, plus verified tool installation. First use explicit per-task xld CLI via a compiler-driver adapter on a disposable clone (driver-specific -fuse-ld/-B/--ld-path verify, no global symlink); then typed in-process LinkRequest API for owned buildlib paths. The adapter must preserve compiler driver CRT selection, argument order and sysroot. Cache keys include engine/runtime version, normalized options, target, all file contents and search-order evidence including absent higher-priority candidates, scripts/response files/archives/sysroot manifest and feature policy. Cache only successful verified output; atomic publish, digest verification, no ambient PATH/toolchain inference. Do not rely on mtimes or only selected files. Buildlib owns DAG, confinement, artifact caching; xld owns link semantics. Prefer independent link invocations over daemon; bounded scheduling uses buildlib job budget; no global lock by default.

crabc owns libc, CRT, compiler helpers, loader and runtime ABI. xld owns build-time object linking and output policy. Test crabc's published static sysroot plus dynamic installed product using its existing consumer/qualification harness, not raw crate build. Validate interpreter path from product metadata, relocation types, TLS model, IFUNC if admitted, init/fini arrays, RELRO, GNU properties, symbol versions and loader lifecycle. Use explicit native images/isolated roots and honor crabc architecture status. Host XSH may use musl while xld targets crabc; crabc allocator/host switch is independent. No duplicate loader; no dependence of crabc bootstrap on unqualified xld.

Seed stage 0 = externally built pinned XSH/xsht, compiler/assembler and mold/lld rescue. Stage 1 = XSH source xld links owned C/Rust objects. Stage 2 = xld links XSH runtime from independently compiled objects (Rust compiler still required), then qualify that runtime running xld. Stage 3 = re-link from identical inputs with successor runtime, compare canonical outputs and behavior, verify recovery with seed. Stage 4 = if XSH obtains qualified native/AOT object emission, link its artifacts directly from typed API, no external linker. Do not claim compiler/assembler independence or fully source-bootstrapped toolchain. Never introduce circular build dependency or remove rescue seed before independent rollback tested.

## Competitive frontier: Bald and Wild

Bald (github `kevinheavey/bald`) is a pinned research reference, an independent test source and an aspirational performance competitor. It does not change xld's scope or correctness gates: mold stays the primary donor and practical regression oracle, and Bald never decides disputed semantics (authority hierarchy in [`qualification.md`](qualification.md)).

Pins: `021e02c5dfd30f9225bf32293f0b38f5630bf27a` (2026-12-13, the benchmarked revision for initial reproduction) and `4c835e44cc49d71d48ae08064ddbcfd425df535b` (2026-12-27, for implementation research). Every measurement records the pin it used.

Bald self-reports ELF 1.60x mold and Mach-O 1.65x ld on its own methodology. That methodology is strong and is what the evaluation lane borrows: A/A controls, paired order-balanced measurements, confidence intervals, Holm-adjusted multiple comparisons, held-out workloads, cold and warm separately, descendant process completion, executing outputs, independent sessions. Its fixed four-thread ELF scorecard: Bald 1.38x mold, Wild 0.98x; by workload Rust driver 1.70x, Zed debug 1.85x, Bevy dylib 1.78x, mold itself 1.19x, C++ LTO 1.15x, ThinLTO 0.96x; Bald loses on single-threaded archives and ThinLTO. Caveats carried with it: 23,430 files (8,207 Rust, 6,047 Lean), created October 2026, recent CI failures, a documented silent `.gnu.linkonce.*` mislink bug, and control proofs that were brittle digests (124 commits changed digests without finding a defect) now being replaced by semantic theorems. Its outputs are one independent reference, never an oracle on their own.

Research directions include benchmark methodology, differential tests, independent validators, parallel symbol resolution and relocation algorithms, dense indexed representations, experimental incremental linking, content-addressed parsed-object reuse, semantic Lean proofs and SIMD-accelerated parsing. Open evaluation work is [XLD-3](../work/tickets/XLD-3.json). PE/COFF and further architectures are out of scope.

### Incremental linking research objective

xld could consume a typed persistent link graph directly from the build system: the build system already knows which objects changed, and the linker retains the symbol graph and selectively recomputes relocations instead of rediscovering what the build system knows. Aspirational research objective, not a delivery promise: 10-100x faster incremental relinking than a full mold link for small localized edits to large programs, with strict semantic equivalence and deterministic invalidation keyed by content, options and engine version, never by mtime.

### Throughput targets

Aspirational research targets, not measurements. Full-link throughput normalized to mold (mold median seconds / xld median seconds):

| ratio | meaning |
| --- | --- |
| 0.25x | substrate feasibility |
| 0.50x | competitive implementation |
| 0.80x | fleet canary |
| 1.00x | mold parity |
| 1.60x | Bald-class |
| 2.00x | frontier leadership |

Recorded xld is still about two orders of magnitude below the first rung: at the `a2a4fe9` fixture baseline xld is 31.6 s against mold 162 ms on x86_64 (195x) and 34.3 s against 164 ms on aarch64 (209x); the `ceb66f6` baseline was 299x and 277x. The XSH substrate campaign is the main lever.

### Evaluation lane

[XLD-3](../work/tickets/XLD-3.json) covers Bald evaluation. It runs outside the correctness gates and never edits the frozen case or passing ledgers.

## Results

The admitted ELF matrix and the static and dynamic gates have native passing receipts in `conformance/passing.tsv`; that evidence is not a claim of production qualification. Performance results and procedures are in [performance.md](performance.md), [Bald evaluation](../evaluation/bald/README.md), [native evaluation](../evaluation/native/README.md), and [Buildlib evaluation](../evaluation/buildlib/README.md). Profile-weighted coverage work is [XLD-4](../work/tickets/XLD-4.json).

### Campaign phase: native-execution-led optimization (owner steering 2026-12-29)

The 2026-12-29 owner review accepted the hybrid execution result (1,352 of 1,459 functions and
98.99% profile-weighted coverage with `--hybrid` at `dab860e79`; native->interpreted boundary
52,961 -> 2,531 calls; fixture ~7.2x faster than the interpreter in user CPU, RSS -34%,
byte-identical output) and the #1792 codegen gains, and directed the campaign from coverage-led
to **native-execution-led optimization**. [XLD-13](../work/tickets/XLD-13.json)
tracks profiling, qualification and the Rust-parity quality campaign. The constraints remain
pure XSH, no PGO, no linker-specific intrinsics and no production linker substitution.

Status and receipts: `evaluation/native/README.md` (profile, qualification) and
`evaluation/native/quality/README.md` (ratchet/slopes); pin state in `tools.toml`.

### Buildlib integration experiment (non-production; owner steering 2026-12-29)

The 2026-12-29 owner review accepted the native-execution results and directed the next
frontier beyond the runtime fixture toward **real fleet link workloads**: a non-production
Buildlib integration experiment linking real products with xld as the candidate and mold
3.1.0 as the production linker and comparison oracle. Production substitution stays gated:
xld is an explicit per-task linker on a disposable clone (compiler-driver adapter, no global
symlink), never a default, and mold/lld rescue stays explicit and recorded.

Workloads:

- **Complete XSH runtime link** — the XSH runtime link set as the dist link line defines it
   (native-static-libs/rlib archives and flags, with Crabc's sealed static product and the
   stock-musl fallback), linked from ordinary ELF relocatable objects (the `dist` fat-LTO
   bitcode is not admitted), then run and smoke-tested against the mold-linked product.
- **Crabc-linked binaries** — static PIE products against the pinned Crabc static libc
   (`rcrt1.o`, `crti.o`, `libc.a`, `libcrabc-builtins.a`, unwind, `crtn.o`) on x86_64 and
   aarch64, compared with the mold-built product.
- **Representative fleet binaries** — real fleet Rust binaries that normally go through a
   compiler driver: xgit, xsht, stuff.

Per workload both linkers get identical inputs and argv: mold builds the oracle product (in
production the default), and xld builds the candidate through an admitted-argument driver
adapter that refuses unknown arguments. Measured: link wall/user/system time and peak RSS;
input size (objects, bytes, sections, symbols, relocations); scaling across object count and
the linker's worker budget where the workload admits it, plus the synthetic large-archive and
high-relocation sweeps; compatibility diffs: output bytes and SHA-256, `compare.xsh` ELF
semantic comparison, refused argv and diagnostics, and runtime behavior (the binary's smoke
invocation or test slice, outputs compared). The fixture ratchet in `conformance/perf.tsv`
stays the gated regression signal; these receipts live in `evaluation/buildlib/README.md` and
are not gates.

Pin state: XSH pin `release-7455894643`; the hybrid conformance board was qualified at
`351069fe4` (the intervening commits add `#1804`/`#1805` runtime operations and docs only, no
translator or codegen change), so it is not re-run at the pin for this experiment.

First result (xgit CLI, x86_64 musl, 228 inputs / 73 MB, 2026-12-29): the exact link found
two defects — xld refused the non-ALLOC OS-specific `.deplibs` section (fixed `5cbb7b9`) and
closed the RELRO region at `.tbss`, producing `GNU_RELRO p_filesz > p_memsz` (fixed
`1b8699b`; `verify.xsh` now checks every segment's memory size, `d3f76b0`); with both fixes
at exact argv, the hybrid native xld took 5.51 s wall / 472 MiB against the interpreted
xld's 79.85 s / 452 MiB (14.5x) and mold 0.43 s / 4.1 MiB (12.8x wall, 116x RSS); receipt in
`evaluation/buildlib/README.md`.

Second result (complete XSH runtime link, xsh product, x86_64, 3,446 objects / 105.7 MB
musl, 3,388 / 105.8 MB Crabc, 2026-12-29): xld links both products — 41,880,720 B vs mold
42,919,864 B (musl) and 42,411,624 B vs 43,468,792 B (Crabc) — `verify.xsh` and smoke identical to
mold; the exact links found two more defects (fixed `4f9759c` merged-section entry chosen by
the addend offset like the donor; `44168a9` relaxed TLS sequence call reported before the
undefined check). Timing as measured through the lane's `run_argv.sh` argv loop (which adds
~8.2 s on x86_64 and ~9.6 s on aarch64 — see the harness correction in the ICF section
below): mold 10.96 s / 9.62 s wall, xld hybrid 176.98 s / 173.13 s, interpreted 511.4 s;
RSS 1.16 GiB vs 7–10 MiB (the mold default fork parent; `--no-fork` is 219–226 MB x86_64 and
the aarch64 `--no-fork` pending). Direct exec (no argv loop): mold `--no-fork` x86_64
0.61–1.38 s musl / 0.68–0.83 s crabc (0.68–0.81 s user, 1.2–2.4 s sys, 220–226 MB RSS), aarch64
1.06–1.89 s musl / 1.27–1.29 s crabc (fork-parent CPU); xld hybrid at main `10ad892` 13.2–14.5 s
musl / 14.1–15.1 s crabc x86_64 and 11.3–15.3 s / 11.3–11.6 s aarch64, with only 0.21–0.36 s of
pre-`enter` CPU. **ICF was
86–89 % of xld's pre-fix hybrid CPU** (147–156 s of 165–176 s; interpreted 392 s of 505 s)
and every other timed phase was under 4 s. aarch64 (native arm64 containers on sentry):
mold matches the oracle (37,065,192 B musl, 37,973,088 B Crabc); xld links both (36,531,184 B
`1c71cd28…`, 37,511,920 B `403acc81…`), verify and smoke identical, interpreted 313 s / 218 s
wall, hybrid 77.5 s / 77.3 s through the loop (direct 11.3–15.3 s / 11.3–11.6 s), ICF was
51–53 % of interpreted and 70–73 % of pre-fix hybrid CPU.

### ICF optimization lane (landed at `aa722c9`; from the complete-product profile)

**Result (2026-12-29, `464854e` + `aa722c9` on main):** attribution on the workload-1 x86_64
musl bundle put **94.4% of the 148.8 s `icf` time in `compute_taken`** (140.45 s: `mark`
copied the `taken` map on every one of 407,179 marks; 508,728 relocations over 66,736
candidates), not in key building (3.19 s) or refinement (0.95 s) — the original guess was
wrong by ~30x. After the change (measured through `run_argv.sh`; direct-exec numbers in the
correction below): musl hybrid **22.49 / 24.79 / 24.25 s wall, ICF 3.44 / 3.86
/ 3.76 s** (was 176.98 s wall, ICF 159.3 s / 148.8 s attribution), crabc **22.29 / 22.05 s,
ICF 3.72 / 3.86 s** (was 165.76 s, ICF ~147 s) — ICF ~43x, whole link ~7.3-7.9x faster,
outputs byte-identical (musl `3818e016…`, crabc `790dcb81…`, xgit `fe6387df…`), RSS
comparable. `make check` 961 passed; both native matrices clean (x86_64 433/433 · 36/36 ·
36/36 · 54/54; aarch64 395/395 · 36/36 · 36/36 · 46/46). New phase table (musl round 1):
ICF 3.44 s, dynamic 3.05, gc 1.72, relocate 1.36, resolve 1.19, select 0.63, merge 0.48,
layout 0.42, emit 0.32, load 0.34, prepass 0.31 — timed total 13.67 s of the 22.5 s wall
(the remaining 8.2 s is the harness argv loop, not XSH; see the correction below). Changes:
dense per-section `taken` list mutated in place and target resolution only on taken records;
candidate content pre-filter (flags + length + `md5` with full byte comparison on hits; only
duplicate-content groups build edge keys); class-local refinement with 64-bit sequence hashes
checked against the real color sequence; sparse per-section FDE drops and untouched objects
skipped in the rebuild; flat section-slot candidate indexing and per-object target caches.
New tests cover multi-round neighbor splitting, same-content/different-flags, and
unique-content singletons between duplicates.

**Harness correction (2026-12-29 evening).** The lane's wall times and `XLD_TIMING` `enter`
ticks were measured through `run_argv.sh`, whose `set -- "$@" "$line"` loop is quadratic in
argc: 8.16–8.38 s wall / 7.77 s user for 3,480 args x86_64 and 9.57 s wall / 9.32 s CPU for
3,471 args in the arm64 container (measured with `/bin/true`). The shell `exec`s the linker,
so the shell's CPU stays in the process: `/usr/bin/time` user time and `enter` ticks (from
`/proc/self/stat`, persisted across `execve`) both include it. The "~8.8 s XSH
preparation/startup before `enter`" was this loop; the XSH captain's micro tests had
already shown compiled argument handling is not slow. Direct exec (`python os.execv` over
the line list, same argv) at main `10ad892` (`aa722c9` + resolve tweak): xld hybrid x86_64
musl **13.22 / 14.49 s wall, 12.88 / 14.16 s user, 0.28 / 0.34 s pre-`enter`, ICF 3.27 /
3.58 s of 13.18 / 14.45 s phase total, 1.21 / 1.18 GB RSS**; crabc **14.08 / 15.08 s wall,
13.68 / 14.63 s user, 0.29 / 0.36 s pre-`enter`, ICF 3.99 / 4.08 s of 14.02 / 15.03 s**;
aarch64 musl **15.29 / 11.33 s wall, 12.25 / 10.34 s user, pre-`enter` 0.33 / 0.25 s, ICF
2.48 / 2.27 s of 12.90 / 10.56 s phase total** (was ICF 52.06 s at `c29a4b6`); crabc
**11.57 / 11.34 s wall, 10.14 / 10.39 s user, ICF 2.21 / 2.27 s of 10.48 / 10.65 s** (was
54.75 s). Direct mold x86_64 (with `--no-fork`; the default mode forks a worker and hides
its CPU/RSS): musl 1.38/0.61 s wall, 0.68/0.60 s user, 2.42/1.22 s sys, 219,840/219,652 KB
RSS; crabc 0.68/0.83 s wall, 0.81/0.62 s user, 225,592/222,904 KB; aarch64 (fork-parent
numbers, `--no-fork` pending): 1.06–1.89 s musl, 1.27–1.29 s crabc. Outputs match the
oracles. All outputs byte-identical to the earlier runs (`3818e016…`, `790dcb81…`,
`1c71cd28…`, `403acc81…`). Corrected effect of the ICF work: x86_64 musl ICF 159.3 s
(attributed) -> 3.3–3.6 s (~45x) and xld total ~169 s -> 13.2–14.5 s (~12x); crabc ~173 s ->
14.1–15.1 s; aarch64 musl ICF 52.06 s -> 2.27–2.48 s (~22x) and hybrid xld work ~62 s ->
10.6–12.9 s; crabc ICF 54.75 s -> 2.21–2.27 s and hybrid ~63 s -> 10.5–10.7 s. vs mold the
complete x86_64 musl link is now ~10–20x wall (0.6–1.4 s) and ~4.7x RSS (0.22 vs 1.02 GB).

Quiet-window x86_64 re-measure at main `5997daa` (2026-12-29 23:24–23:44Z, threadripper
load1 6.4–7.2, direct exec): mold `--no-fork` musl 0.30/0.25 s wall, 0.73/0.70 user, 3.05/3.70
sys, 243–248 MB RSS; crabc 0.31/0.28 s wall, 226 MB RSS; xld hybrid musl 14.40 s wall (13.73
user, 1,027,264 KB), crabc 13.42/11.63 s (970,600/975,200 KB). So ~48–58x wall and ~4.2x RSS vs
mold x86_64. Also fixed a native-lex regression in `5997daa`: the `10ad892` optional-list index
in `unresolved.references` was rejected by the newer native-lex ("an index into a value that
nothing holds"), making the function interpreted and `layout` 0.47 → ~3 s; the rewrite compiles
(1,355/1,463) and layout is back to 0.41 s.

Current profile (direct exec, main `10ad892`+): x86_64 musl timed phases — ICF 3.27–3.58 s,
`dynamic` 2.97–3.25, `gc` 1.56–1.80, `relocate` 1.31–1.36, `resolve` 1.21–1.33, `select` ~0.6,
`merge` 0.45, `layout` 0.42, `load` 0.31, `emit` 0.29, `prepass` 0.29, `publish` 0.17; crabc
ICF 3.99–4.08, `gc` 2.16–2.46, `resolve` 1.70–1.95, `dynamic` 1.63–1.66, `relocate` 1.12–1.15;
aarch64 musl `layout` 2.37–2.95, ICF 2.27–2.48, `gc` 1.69–1.81, `resolve` 1.13–1.32,
`relocate` 0.72–0.87. There is no remaining pre-link preparation cost (0.21–0.36 s).

### Memory efficiency lane (landed at `394cd78`; owner steering 2026-12-29 evening)

Owner steering: the ~1.2 GB RSS of the complete XSH link (then thought to be vs mold's
7–11 MB — that was mold's fork parent; mold `--no-fork` is ~220 MB, still ~4.7x smaller than
xld) is the priority before linker parallelism; rank allocations by function, inspect scaling, fix top retention
sites generically.

**Result:** baseline VmRSS by phase at `895fadb` (x86_64 musl, direct exec): enter 74 MB,
load +109 (183), **select +320 (504)** — `select_with_roots` plus a whole-object copy in
`version_names.normalize` — gc +98 (611), icf +143 (754), resolve +104 (874), dynamic +50
(923), layout +23 (947), relocate +58 (1,004), pack +17 (1,021), **emit +158 (1,179)**, HWM
1,177,664 KB. Attribution (temporary `XLD_MEMDUMP` build, removed): 3,886 selected objects,
211,627 sections, 245,118 symbols, 71,515 relocation tables (668,687 relocations); at peak
~70 MB runtime + 108 MB input file bytes held by sources/views + ~180 MB parsed object graph
(59 Section records, 30 names, 50 symbol columns, 33 relocation records) + ~53 MB
site/import/export maps kept to the end (object sites 14, resolved sites 14, import_index 17
built even with no libraries, exported 8) + 33 MB relocated bytes + 12 MB packed runs +
158 MB emit transient (Entry 17, strings 20, tables 9, 42 MB image duplication) + 108 MB
stamp copy; the rest is allocator-resident freed pages.

Fixes (`6320292`, `1c835a4`, `394cd78`): parse owns each non-table section's bytes once
(`bytes.with_bytes`, not a view over the whole input) and empties table-section bytes after
reading them; `load` captures bytes only for `--repro`; `versioning.apply` skips the export
map for plain static; link clears selection, GC/ICF resolution maps, unprinted
removed/groups lists, merge intermediates and post-relocate relocations; `serialize` fills
a zeroed image in place and `stamp_placement` patches the build id in place; discarded
sections share one record.

**Measured (threadripper, direct exec hybrid, 2 rounds):** peak RSS musl **1,186,904 /
1,168,732 → 1,024,068 / 1,022,816 KB (−13.1 %, 11.14 → 9.68 B/input B)**; crabc **1,133,100 /
1,088,920 → 976,096 / 975,612 KB (−12.2 %)**; fixture 291,888 → 282,888 KB (−2.7 %);
aarch64 (re-timed 2026-12-30 at main `6053696`, arm64 containers): musl **1,127,460 /
1,107,048 → 922,324 / 933,196 KB (−17 %)**, crabc **1,136,900 / 1,141,032 → 992,304 / 989,976 KB
(−13–14 %)**, outputs `1c71cd28…` / `403acc81…` identical, aarch64 `layout` 2.4–3.0 → ~1.5 s;
synthetics 27.25 / 54.50 / 108.99 / 211.45 MB: 279→243, 409→378, 661→648, 1,773→1,658 MB
(sublinear in input bytes: ~6–9 B per input byte for object-copy workloads). Wall unchanged
(musl 20.11/16.41 vs 19.47/17.43 s; crabc 14.46/13.55 vs 13.55/12.84). Outputs byte-identical
(`3818e016…`, `790dcb81…`, fixture `e710c9c1…`); `make check` 965, purity clean; x86_64
matrix 433/433, 36/36, 36/36, 54/54, ratchet no loss; fixture perf ratchet no regression
(exec alloc bytes −5.3 %, count −6.9 %, peak −5.2 %). Receipt: `evaluation/buildlib/README.md`
"Memory: peak RSS of the complete XSH runtime link". Remaining headroom: resolution objects
and layout kept through emit, relocation tables (33 MB) kept through serialize (clearing
earlier raised RSS via allocator residency), selection maps, per-symbol emit Entry lists;
XSH-side notes for the runtime lane (block-scoped slots, zero-length slice views, allocator
purge). Fleet campaign since then: workload 2 (Crabc static PIE lua/luac/rustcrabc/xsht-crabc,
x86_64 + aarch64), workload 3 (xsht/stuff x86_64 musl, xgit ARM64) and workload 4 (jaq and
fz CLIs x86_64 musl: fz `compare.xsh` equivalent semantics, jaq +0.46 % merged-table bytes,
both verified and smoke-identical; aarch64 fz static Exec matching xgit's known deltas) receipts in `evaluation/buildlib/README.md`; `0fec2c4` fixed the static-PIE `.dynamic` `sh_link=0`
readelf warning (a static PIE now emits a one-byte `.dynstr` linking the header; make check
966, both matrices clean). `da2fb60` closed the aarch64 Crabc static-PIE size gap: the relro
region is padded to the page end with the donor's `.relro_padding` NOBITS section (which also
keeps a strip pass from cutting the segment's zero tail — the lost `donor/large-max-page-size-strip`)
and the next chunk resumes a page past the last relro chunk, so no zero gap is written and the
following writable section starts its own load; aarch64 lua 849,048 → 788,952 B (mold 789,712),
luac 622,728 → 618,192 (mold 617,904), rustcrabc 483,888 → 428,728 (mold 430,080); x86_64 lua
734,560 → 734,176 (mold 738,984), xsht-crabc 47,584,088 → 47,583,648; `compare.xsh`'s
`.relro_padding` line is gone; make check 966, both matrices clean.

Hybrid phase round `40f5e35`: `icf.fold` ran interpreted in the hybrid linker (it called
`symbols.resolve`, a module call native-lex refuses, and `Bytes.md5`); it now takes the
resolution `link.xsh` already computes and reads content hashes through a small interpreted
`content_key` helper entered by a verified boundary. `--hybrid` compiles 1,357 of 1,465
functions (34 boundary sites in 25). On the w1 musl bundle (x86_64, hybrid, 2 alternating
rounds vs `1c6bf64`, output `a86434b6…` identical): `icf` **4.056 / 3.938 → 1.370 /
1.481 s**, phase total **15.689 / 15.458 → 12.754 / 12.694 s**, user CPU 24.46 / 23.82 →
20.99 / 21.06 s; make check 966, both matrices clean. Remaining largest phases: `dynamic`
3.5–3.7 (`parts` still interpreted: it uses the `dynsec` module), `gc` 1.8, `relocate` 1.5,
`icf` 1.4, `resolve` 1.2.

### Crabc static qualification (landed 2027-01-02)

CoS steering of 2027-01-02 03:19Z (acting for the owner) released XLD-1: "move xld past isolated
qualification". The owner-named Crabc static sysroot is the one XSH release
`07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` pins in its `dev/crabc.lock`: Crabc release
`9e3b3d6cb8670098d07a99885dc77a82e5821e3d`, archives `crabc-static-<triple>-unknown-linux-musl.tar.xz`
pinned in `crabc.lock` (x86_64 `f71ca9c5…` 2,006,896 B, aarch64 `c3aee4fa…` 1,997,368 B) and the
release's `crabc-sysroot-receipts.json` (`8373423b…`, 672,425 B). [XLD-14](../work/tickets/XLD-14.json)
tracks it. `dev/crabc.sh` fetches and digest-verifies both, then `dev/lab/crabc.xsh` extracts the
archive inside the lab, verifies the sysroot manifest (every listed file's SHA-256, no unlisted
entries), the receipts and `libc.a` member by member (1,731 x86_64 / 1,733 aarch64 members), and
links the five C fixtures in `tests/crabc/` ([`conformance/crabc.tsv`](../conformance/crabc.tsv),
10 cases: static PIE and static Executable) twice with xld and once with mold 3.1.0 on the native
host, checking byte-identical xld outputs, `verify.xsh`, `compare.xsh` (equivalent, or static-PIE's
four mold-only empty tables) and identical runtime behaviour. Receipts are in
[`evaluation/crabc/README.md`](../evaluation/crabc/README.md). Result: 10/10 on x86_64 (threadripper)
and 10/10 on aarch64 (sentry ctrs); xld is smaller than mold by 0.94–1.28 % (x86_64) and 256–720 B
(aarch64). The `crabc-static` unit is `landed` with check `sh dev/crabc.sh`; acceptance is the
coordinator's. The per-step verdicts for the other held steps are in
[XLD-1](../work/tickets/XLD-1.json) and [`conformance/briefs.md`](../conformance/briefs.md):
`crabc-dynamic` stays blocked on Crabc's own loader/CRT qualification (the same release's
`dynamic-product-state.json` says `campaign_complete: false`), `buildlib` on an approved
`laputa-systems/buildlib` change, `canary` on buildlib plus the performance gate, `self-host`
Stage 4 on XSH native/AOT object emission (workload 1 already links and runs the XSH runtime on
both targets), `macho` on owner scoping.

### Crabc consumer qualification: xld as opt-in comparison linker (principal review 2027-01-02)

The principal's 2027-01-02 review accepted the Crabc-static qualification (XLD-14) and the
native-execution results, and directed xld into the P0 Crabc consumer qualification workflow as
an **opt-in comparison linker** rather than an isolated linker campaign; a bounded Buildlib
integration is authorized under XLD-1 and production substitution stays gated. The four steps,
each a ticket:

1. [XLD-15](../work/tickets/XLD-15.json) — qualify the native-allocator Crabc static sysroot
   (Crabc's 2027-01-02 cutover) with xld: pin the new Crabc release and the XSH release whose
   `crabc-sysroot-receipts.json` names it in `crabc.lock`, and run `sh dev/crabc.sh` on both
   native processors.
2. [XLD-16](../work/tickets/XLD-16.json) — done (`15ed223`, Buildlib PR #230, buildlib main
   `912da86`): an explicit digest-pinned xld provider in Buildlib behind an opt-in (mold stays
   the default). `crabc_cargo --xld NAME` resolves a source.archive locking a full commit in
   `version` with size and SHA-256 from `sources.lock.json`, runs it under the pinned `xsh`,
   and records the linker identity in the trace header and the link receipt's `linker` field.
3. [XLD-17](../work/tickets/XLD-17.json) — done (receipts in
   [`evaluation/crabc-consumer/README.md`](../evaluation/crabc-consumer/README.md)): the opt-in
   xld provider (`crabc_cargo --xld`) linked the XSH `xsh`/`xsht` and XTTY `xtty` Crabc products
   against Crabc `327afdb7` on x86_64 and aarch64, dual-linked against mold with provider
   receipts (`linker: xld 1cc093b2…`). xld outputs are 0.37–2.43% smaller than mold, all pass
   `verify.xsh`, `compare.xsh` reports only the known static-PIE table omissions (plus the
   x86_64 `__tls_get_addr` symbol line both builds carry), and behavior matches mold. No xld
   defect found; XTTY has no `--binary` receipt because it links the prebuilt standard library.
4. [XLD-18](../work/tickets/XLD-18.json) — mold stays the production linker until the
   performance, correctness and recovery gates are met; the policy and gates are recorded.
5. [XLD-19](../work/tickets/XLD-19.json) — measure the newest compiler's full-product
   performance at the `752192c27` pin (whole XSH hybrid link wall/RSS, translation latency),
   which the review flagged as unmeasured.

### Known gaps

- `__rela_iplt_start` and `__rela_iplt_end` are absolute zero: STT_GNU_IFUNC is not implemented. See [XLD-12](../work/tickets/XLD-12.json).
- The merge pass adds the AMD64 displacement width back to an executable section-symbol PC-relative addend (`addend + pc_bias`) before picking an entry; a data relocation uses its addend directly. An instruction with a trailing immediate folds that immediate's width in too (`movl $7, c+4(%rip)` has addend -4 and bias 8), which the width-only bias does not see. GNU ld 2.45.1, LLD 23.1.7 and mold 3.1.0 (54645248 and locked 8293c8b8) map only the addend, so the explicit reference's result depends on their merge order; ticket XLD-2 records the repro evidence.
- `xld` records per-phase timestamps, CPU ticks and RSS/HWM when `XLD_TIMING` names a file ([`performance.md`](performance.md)); the paired ratchet harness is `make perf` / `make perf-record`, and `emit` is split into `relocate`, `pack` and `emit`. Wall time and RSS are context-only until a quiet-host gate exists. `.gcc_except_table.<symbol>` sections already merge into one `.gcc_except_table` output section as mold does (the fixture output shows the same merged section in both linkers).
- Standards gate `e359f28..89358a3` ran with a fresh River DeepSeek reviewer (verdict must-fix, 20 grouped findings). Disposition: not applied where the repository's own contract wins — donor-worded exit status 1 and refusal text (`tests/ladder/common.inc`, `src/cli/arguments.xsh`), `--help` refused by name, `Str` paths in `Request`, flat `LinkError` messages, and table-driven CLI dispatch are deliberate, documented shapes; signal handling in `src/main.xsh` and atomic staging wait for an XSH signal API; `dev/` shellcheck disables, `sh -c` wrappers and the deleted `dev/check.sh` cases-table validation (including duplicate-row detection in `dev/score.awk`) are follow-up hardening. Remaining findings are tracked in [XLD-11](../work/tickets/XLD-11.json).
- The commit `e704d4c` is titled as a documentation change but holds the judge and the first linker; the commit after it says so.

### For the owner

Ticket [XLD-1](../work/tickets/XLD-1.json) records the held steps as an owner hold.

- Decided: `--repro`, `--chroot`, `--gdb-index` and `--icf` are in scope. They are ordinary linking features that need no other program. `-run` is out of scope: it starts another program with the linker substituted, which the agent contract forbids. xld refuses it by name, and `conformance/cases.tsv` excludes its four donor cases with that reason. Before that decision the static totals were 50 and 58.
- Released 2027-01-02 03:19Z (CoS steering acting for the owner): the Crabc static sysroot may be qualified — done, `crabc-static` landed (see `Crabc static qualification`). Still blocked: Crabc dynamic loader/CRT (until Crabc declares its dynamic product qualified), the canary, self-hosting, Mach-O, production substitution and graduation; the non-production Buildlib integration experiment above (complete XSH runtime, Crabc-linked binaries, representative fleet binaries, mold as oracle) is authorized, but changing `laputa-systems/buildlib` needs the owner.
