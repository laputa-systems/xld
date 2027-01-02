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

`conformance/units.tsv` is the only list of units, their dependencies, owners and state; `conformance/briefs.md` describes each. `make next` and `make status` read them. Order: the ladder up to static musl, then static PIE and the dynamic outputs, then one pack of donor cases per feature, then the gates.

- `static-gate`: every ladder and static case passes natively on both processors, with the same bytes from every host.
- `dynamic-gate`: every counted case passes natively on both processors.
- `performance` starts after `static-gate`. The crabc units, buildlib integration, the canary, self-hosting and Mach-O need the owner.

## Integration and bootstrap independence

Buildlib already has typed CTarget/MakeTask, CProgram/CSharedLibrary, link argv stamps and BUILD_EPOCH, plus verified tool installation. First use explicit per-task xld CLI via a compiler-driver adapter on a disposable clone (driver-specific -fuse-ld/-B/--ld-path verify, no global symlink); then typed in-process LinkRequest API for owned buildlib paths. The adapter must preserve compiler driver CRT selection, argument order and sysroot. Cache keys include engine/runtime version, normalized options, target, all file contents and search-order evidence including absent higher-priority candidates, scripts/response files/archives/sysroot manifest and feature policy. Cache only successful verified output; atomic publish, digest verification, no ambient PATH/toolchain inference. Do not rely on mtimes or only selected files. Buildlib owns DAG, confinement, artifact caching; xld owns link semantics. Prefer independent link invocations over daemon; bounded scheduling uses buildlib job budget; no global lock by default.

crabc owns libc, CRT, compiler helpers, loader and runtime ABI. xld owns build-time object linking and output policy. Test crabc's published static sysroot plus dynamic installed product using its existing consumer/qualification harness, not raw crate build. Validate interpreter path from product metadata, relocation types, TLS model, IFUNC if admitted, init/fini arrays, RELRO, GNU properties, symbol versions and loader lifecycle. Use explicit native images/isolated roots and honor crabc architecture status. Host XSH may use musl while xld targets crabc; crabc allocator/host switch is independent. No duplicate loader; no dependence of crabc bootstrap on unqualified xld.

Seed stage 0 = externally built pinned XSH/xsht, compiler/assembler and mold/lld rescue. Stage 1 = XSH source xld links owned C/Rust objects. Stage 2 = xld links XSH runtime from independently compiled objects (Rust compiler still required), then qualify that runtime running xld. Stage 3 = re-link from identical inputs with successor runtime, compare canonical outputs and behavior, verify recovery with seed. Stage 4 = if XSH obtains qualified native/AOT object emission, link its artifacts directly from typed API, no external linker. Do not claim compiler/assembler independence or fully source-bootstrapped toolchain. Never introduce circular build dependency or remove rescue seed before independent rollback tested.

## Competitive frontier: Bald and Wild

Bald (github `kevinheavey/bald`) is a pinned research reference, an independent test source and an aspirational performance competitor. It does not change xld's scope or correctness gates: mold stays the primary donor and practical regression oracle, and Bald never decides disputed semantics (authority hierarchy in [`qualification.md`](qualification.md)).

Pins: `021e02c5dfd30f9225bf32293f0b38f5630bf27a` (2026-12-13, the benchmarked revision for initial reproduction) and `4c835e44cc49d71d48ae08064ddbcfd425df535b` (2026-12-27, for implementation research). Every measurement records the pin it used.

Bald self-reports ELF 1.60x mold and Mach-O 1.65x ld on its own methodology. That methodology is strong and is what the evaluation lane borrows: A/A controls, paired order-balanced measurements, confidence intervals, Holm-adjusted multiple comparisons, held-out workloads, cold and warm separately, descendant process completion, executing outputs, independent sessions. Its fixed four-thread ELF scorecard: Bald 1.38x mold, Wild 0.98x; by workload Rust driver 1.70x, Zed debug 1.85x, Bevy dylib 1.78x, mold itself 1.19x, C++ LTO 1.15x, ThinLTO 0.96x; Bald loses on single-threaded archives and ThinLTO. Caveats carried with it: 23,430 files (8,207 Rust, 6,047 Lean), created October 2026, recent CI failures, a documented silent `.gnu.linkonce.*` mislink bug, and control proofs that were brittle digests (124 commits changed digests without finding a defect) now being replaced by semantic theorems. Its outputs are one independent reference, never an oracle on their own.

Absorption, in priority order: benchmark methodology and A/A controls (immediate); ELF differential test corpus (immediate); independent output validators (immediate); parallel symbol resolution and relocation algorithms; dense indexed representations; incremental linking (experimental); content-addressed parsed-object reuse; semantic Lean proofs; SIMD-accelerated parsing and symbol processing; Mach-O research (later). PE/COFF and further architectures are out of scope.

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

Unit `bald-frontier` independently reproduces Bald's benchmarked numbers at pin `021e02c5df` and evaluates its ELF differential corpus and independent validators. It runs outside the correctness gates: it never edits `conformance/cases.tsv` or `conformance/passing.tsv`. Start with the same workload objects and flags across mold, Bald and xld at the same thread count, paired interleaved runs with A/A controls, recording pins, host, load and raw samples.

## Status

The campaign is running. main holds the judge, the lab for both processors, a linker for static executables, static PIE with musl, static TLS, `-r`, dynamic PIE, shared libraries and `dlopen`, and the static donor pack cases.

### Handoff (2026-12-30, final wind-down)

**State.** main `ae3147b` (== origin/main); XSH pin `release-72cf45b24b4dbb02ef9ff7f34cef86637dbacdd2`
(tools.toml, lab locks, perf baselines, quality, coverage). Branches: `origin/pin-82c` at `af71beb`
(incomplete next-pin bump, below). No worktrees, no dirty checkouts. Hosts: sentry is the only
macOS host (m1-max carries nothing of XLD); threadripper held the x86_64 build/measurement
scratch. `.work/` is disposable and recreated by `make check` (`dev/setup.sh`) and `dev/lab.sh`
(lab image `xld-lab:*` rebuilt on demand).

**Shipped in the last session** (all on main, pushed):
- memory round `a731256`/`f4f5cbc`: `relocate_and_pack` (relocated pieces die in its frame) and an
  early relocation-table clear before serialize; w1 musl hybrid peak RSS 775.0 → 766.4 MB; probe
  attribution in `evaluation/buildlib/README.md`.
- hardening round `bec088b`…`ae3147b`: static Executables get the donor's RELRO layout (`ordered =
  pie or Exec or Static`; `.relro_padding` after a trailing `.tbss`); `dev/lab/verify.xsh` checks
  RELRO coverage/alignment/padding, BIND_NOW and static-PIE `.rela.dyn` (with `--no-relro` for
  `-z norelro` links); `verify-controls.sh` 17 mutations; the `hardening` unit gates `canary`;
  aarch64 fleet receipts for xsht, stuff, jaq, fz, xgit; fixture perf baselines re-recorded at the
  RELRO layout (x86_64 35,762 ms / 3,418 ticks, sha `15be7c19…`; aarch64 16,195 ms / 1,505 ticks,
  sha `be6a5ae5…`; `compare.xsh` equivalent to mold); docs/qualification.md gate paragraph,
  docs/performance.md note.
- earlier in the session: pin `72cf45b24` (`091b78b`…`8cef832`), relro padding `da2fb60`,
  static-PIE dynstr `0fec2c4`, `icf.fold` compile `40f5e35`, workload 4 receipts `68ba0d3`/`aaf2ed5`.

**In flight — XSH `release-82c0f8037fe2991fd9175463bff5958a47241e33`.** Carries step 3c (#1842
`ExprModuleCall`: xld hybrid compiles 1,368 → **1,376 of 1,467**; `link.build_report`,
`separate_debug.split`, `io/entropy.secure`, `io/files.publish_stdout`, `io/host_paths.host`,
`io/scripts.present` compile; 15 → 0 `ExprModuleCall` refusals) and 3d (#1841 SqliteDb, unused by
xld) on top of 72cf45b24. Linux assets are published and verified: xsh x86_64-linux-musl
31,745,000 `7b02608ca2fb9f78ca6358ccdbb90f90fbf6dc7c1e9b417d487ee7829e90c35c`, xsh aarch64-linux-musl
25,093,192 `b54fb9c47268224ddd02f1bba93ee4452e488ed7fe1dead96a6b57dad141aeb9`, xsht x86_64-linux-musl
47,880,808 `ce0f829a84b180eda245dd22a8440ad6679fdcd7eb9f9553cd406500a0e41dc8`, xsht aarch64-linux-musl
35,904,712 `63ede4af64de0112c0f0f4c636576f87dab535d955d792e9aa91a1825de3e232`, SHA256SUMS 305 B
`4c50af9b59e6d58754498499c1b90bb3f6134306a5a1fd454dcdc226a7a015ca`. **The Darwin assets are
missing**: release run 52843599246 failed `Package aarch64-apple-darwin` (the runner on m1-max was
stopped mid-build during the wind-down) while the Linux pre-release published; the XSH captain
reran the failed job (attempt 2 was queued at wind-down). Branch `origin/pin-82c` (`97297f2`:
`af71beb` bumps `tools.toml`'s revision and the four Linux entries, `97297f2` records the locks)
leaves the two `aarch64-apple-darwin` entries pointing at 72cf45b24, so **do not merge it until
they are amended**. Its 23:11Z pin pass built `xld-lab:569105234f16eb75` on both hosts and both
matrices ran clean at 82c0f8037 (x86_64 433/433 · 36/36 · 36/36 · 54/54 on threadripper, aarch64
395/395 · 36/36 · 36/36 · 46/46 on sentry, ratchet no loss); the lock files are in the branch. Not
done for 82c: Darwin digests, perf/quality/coverage re-records, docs pin section.

**Resume the pin** when `release-82c0f8037…` has 19 assets: fetch the two Darwin sizes/digests, fix
the `[targets.aarch64-apple-darwin]` and `[xsht.aarch64-apple-darwin]` entries in `tools.toml` on
`pin-82c`, fast-forward main, then repeat the 72cf45b24 sequence (docs/performance.md "Pin
`release-72cf45b24`", commits `091b78b`, `aa8fe84`, `07e5815`, `8c56abd`, `8cef832`): `sh
dev/lab.sh true` (rebuilds the lab image from tools.toml), `sh dev/lab.sh sh -c "sh
dev/lab/tools.sh write; sh dev/lab/tools.sh check"` (locks), matrices (`XLD_JOBS=8 sh dev/score.sh`
on threadripper; `DOCKER_CONTEXT=ctrs XLD_JOBS=4 sh dev/score.sh` on sentry arm64), `sh dev/perf.sh
--target x86_64 --rounds 3` then `--record`, `.work/tools/xsh dev/perf-report.xsh -- record
conformance/perf.tsv .work/tmp/perf-x86_64.tsv`, `XSH_REPO=… XSH_REF=82c0f8037… QUALITY_IMAGE=…
QUALITY_TARGET=… sh dev/quality.sh --rounds 3 --record` (x86_64), a `native-lex package --hybrid
src/main.xsh` for the coverage header (and the hybrid compiled count), the docs section; aarch64
perf only in a quiet slot. `bump_tools.py` is in scratch only (`.work` is disposable; the six
lock/perf/quality/coverage commands above are in `dev/`).

**Blocked on the owner** (`work/tickets/XLD-1.json`, `work/decisions/xld-1-held-units.json`):
canary (now also gated on the accepted `hardening` unit), buildlib, crabc-static, crabc-dynamic,
self-host, macho. XSH-side pending: #1849, #1852 (bytes.zero Arc-direct), #1857.

**Storage after the wind-down cleanup** (bounded cleanup, sentry + threadripper; m1-max was not
touched — XLD has nothing there). Removed: sentry `xld/` `.work` (620 MB: scratch, `.work/tools`,
donor src, runtime fixture, pin logs/scripts) and the ctrs `xld-lab` images `f96f026113791b92`
(72cf45b24) and `569105234f16eb75` (82c0f8037); threadripper `native-lane` (11.2 GB: lane clone,
`xsh-*` checkouts and cargo targets, binaries), `~/fleet-link` (3.3 GB: workload 1 bundle, objects,
xld-src), `~/w2` (2.8 GB: fleet builds), the XLD lane scratch (`icf-opt` 3.0 GB, `mem-eff` 3.8 GB,
`perf-phases` 2.7 GB, `prof-oracle` 1.5 GB, `xsht-prof` 5.7 GB, `icf-matrix`, `fix-check`,
`dynstr-check`, `probe-main`, `w1-sample-out`, their scripts), the `/tmp` pin/measurement scripts,
and the four threadripper `xld-lab` images (569105234f16eb75, f96f026113791b92, cb1dd505a5154b58,
7d510da222244a32), and the threadripper `~/fleet-link` remnant and xld `.work/tmp` (103 MB);
threadripper disk went 136 → 236 GB free. Everything removed is rebuildable from
the repo: `.work` by `make check`/`dev/lab.sh`, the lab images by `dev/lab.sh`, the lane clone by
`git clone` of the lane repo. Kept: the repos themselves (`~/repos/laputa-systems/xld`, `xsh` and
the other fleet repos on sentry; the frameworks/other threads' scratch on threadripper such as
`~/work`, `~/xsht-probe`, `~/native-trial-*`, shared `xsh-test` images, kache daemons — not
XLD's to remove); origin branches `main` and `pin-82c`; `conformance/passing.tsv` receipts.

### Crabc static qualification (2027-01-02)

CoS steering of 2027-01-02 03:19Z (acting for the owner) unblocked XLD-1. The owner-named Crabc
static sysroot is the one XSH release `07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` pins in its
`dev/crabc.lock`: Crabc release `9e3b3d6cb8670098d07a99885dc77a82e5821e3d`, archives
`crabc-static-<triple>-unknown-linux-musl.tar.xz` pinned in `crabc.lock` (x86_64 `f71ca9c5…`
2,006,896 B, aarch64 `c3aee4fa…` 1,997,368 B) and the release's `crabc-sysroot-receipts.json`
(`8373423b…`, 672,425 B). `dev/crabc.sh` fetches and digest-verifies both, then
`dev/lab/crabc.xsh` extracts the archive inside the lab, verifies the sysroot manifest (every
listed file's SHA-256, no unlisted entries), the receipts and `libc.a` member by member (1,731
x86_64 / 1,733 aarch64 members against the receipts' names, sizes and digests), and links the
five C fixtures in `tests/crabc/` (`conformance/crabc.tsv`, 10 cases: static PIE and static
Executable) twice with xld and once with mold 3.1.0 on the native host, checking byte-identical
xld outputs, `verify.xsh`, `compare.xsh` (equivalent, or static-PIE's four mold-only empty
tables), and identical runtime behaviour. Receipts are in `evaluation/crabc/README.md`. The
unit is `landed` with check `sh dev/crabc.sh`; acceptance is the coordinator's.

### Where it stands

99 units: 61 accepted, 30 landed, 2 pending (`bald-frontier`, `native-coverage`) and 6 blocked on the owner as of `ae08596`; `crabc-static` landed at the CoS steering of 2027-01-02 (see `Crabc static qualification` above), making 61 accepted, 31 landed, 5 blocked. `make status` prints this and the recorded passes. Every admitted case passes natively on both processors; the x86_64 column is the threadripper refresh at `99bfed0` (`passing.tsv` updated with two rows, no loss) and the aarch64 column the ratchet at `99bfed0`:

| Suite | aarch64 | x86_64 |
| --- | --- | --- |
| Own ladder | 36 of 36 | 36 of 36 |
| Donor, static | 46 of 46 | 54 of 54 |
| Donor, dynamic | 395 of 395 | 433 of 433 |

`pack-non-utf8` landed at `99bfed0` and was accepted: XLD adopts XSH's byte-native argv (`proc main(...argv: List[Bytes])`, already in the pinned `be6de066` release), decodes argument, response-file, linker-script and archive name bytes with the bijective ELF name codec, and restores the bytes at every filesystem boundary and in emitted tables (`src/io/host_paths.xsh`). `static-gate` and `dynamic-gate` are accepted; every admitted donor and ladder case passes natively on both processors, and all landed packs are accepted. The 29 landed units are the components (`inputs`, `got`, `gc`, `dynamic-pie`, `shared-library`, `pack-static`, etc.) that the gates build on.

Since the first dynamic slice, roughly forty pack and follow-up units landed: scripts/version/export/needed/relocatable/relr/TLS/diagnostics/map/emit-relocs/hardening/files/gc/icf/strip/gdb-index/debug-sections/weak/archives/dynamic/thunks/section-placement/copyrel-plt families, plus amd64 follow-ups (`pack-amd64-pie-copyrel`, `pack-amd64-misc`, `pack-amd64-exception`, `pack-amd64-dynamic-reloc`, `pack-amd64-tls-large`, `pack-amd64-dynamic-layout`, `pack-amd64-apx-relax`) that closed x86_64-only rows in already-landed packs (`donor/arch-x86_64-relax`'s APX r16-r31 GOTPCRELX relaxation was the last one).

`performance` landed at `30a5bb4` and was accepted: `XLD_TIMING` phase marks landed with `docs/performance.md`, and the paired fixture harness (`dev/perf.sh`, `dev/perf-report.xsh`, `dev/runtime-fixture/perf.xsh`, `conformance/perf.tsv`) records the baselines and gates deterministic regressions. Of the blocked units, `crabc-static` was released by the CoS steering of 2027-01-02 and landed; the rest wait (`crabc-dynamic` on crabc's own qualification, `buildlib` on an approved change to that repository, `canary` on `buildlib` and the performance gate, `self-host` on the canary gate and XSH native emission, `macho` on the owner's scope).

An early fleet-scale static-link feasibility fixture (`dev/runtime-fixture`, `docs/runtime-fixture.md`) links an independently compiled XSH runtime object closure (1,309 objects, 36.7 MB on aarch64; 1,217 objects, 35.1 MB on x86_64 via `TARGET=x86_64`) and compares `xld` with mold. The paired performance harness (`make perf`, `conformance/perf.tsv`, [`performance.md`](performance.md)) recorded baselines at `ceb66f6`, after `XLD_TIMING`'s `emit` mark was split into `relocate`, `pack` and `emit`: on x86_64 (threadripper, load 4.5-9.6) mold 155 ms wall / 3 ms CPU / 41 MB RSS against xld 46.4 s wall / 46.2 s CPU / 485 MB RSS with 46.8 GB execution allocations; on aarch64 (mac lab) mold 158 ms against xld 43.7 s, 540 MB RSS, 47.9 GB allocations. Both outputs are smaller than mold's and pass `verify.xsh`, `compare.xsh` and the behavior check. Phase marks attribute relocation application (`relocate`) to 44% of the aarch64 link and 28% of the x86_64 link, `select` to 43% (x86_64) and 18% (aarch64), `merge` to 16-21%, while `pack` is under 0.2% and serialization (`emit`) 0.6-2%. The lab substrate-performance lane (LAB-9/LAB-10/LAB-11, `joshuarli/lab`) measured 68-47 GB allocated for the 36.7 MB aarch64 input, attributed 73% of execution bytes to `is_dead`/`got_relaxation`/`section_address` (the `relocate` phase), and prototyped shared/frozen list evaluation (xsh#1669, merged at 2e7444b0a: aarch64 execution allocations 47.69 -> 15.88 GB, CPU -18.4%, wall -7.5%, outputs byte-identical) plus dense typed arrays, byte builders and allocation-free scalar reads.

### Resume here

The correctness campaign is complete on the admitted matrix: both native gates are accepted and every admitted case passes at least once natively on both processors (`conformance/passing.tsv`; the x86_64 column is refreshed when the x86_64 native matrix runs at the current pin). The frontier is performance and the XSH substrate. `release-cbfcff179` was pinned at `ce0b27c`, `hill/perf-substrate-adopt` merged at `e26c5bc` and landed at `a2a4fe9`, and `a18d27b` re-baselined the fixture: x86_64 31.6 s wall, 9.835 GB execution allocations, 48.37 M allocations, 420.8 MB peak RSS against mold 162 ms; aarch64 34.3 s against 164 ms. `hill/perf-columnar` is ready at `7a621cb` (rebased on main; 951 tests pass, purity ok, output SHA identical): on the local pair at XSH master `f23d8dd33` it measured 36.4/35.9 s wall, 9.019 GB execution allocations (-8.3%), 44.95 M allocations (-7.1%) and 220.8 MB peak (-35.5%) against main's 47.2/47.6 s, 9.836 GB, 48.41 M and 342.06 MB, and on the `cbfcff179` release pair 9.019 GB at 41.95/44.6 s. It lands with the next pin bump. That pin also carries the XSH fixes for the `donor/many-output-sections` x86_64 timeout that one run at `a18d27b` hit (a pre-existing, ASLR-dependent shared-list write pathology, XSH #1706; verified 24 s pass on `f23d8dd33`), and for the helpers-with-a-call-in-a-match-arm frame cost (#1703/#1707 and the remaining proof change). The `bald-frontier` unit (evaluation lane) is pending review and acceptance: first numbers, the
x86_64 qualification run with A/A arms and a 4-thread budget (`evaluation/bald/qualify.xsh`) are
in `evaluation/bald/README.md`; the ARM64 run and a pinned aarch64 build remain. The native
execution feasibility experiment is recorded in `evaluation/native/README.md` and
[`performance.md`](performance.md): at XSH `35e375a97` the translator covers 290 of 1,407 xld
functions (20.6 %, none of the 25 hottest) and a covered scalar kernel runs 42.5x faster native
while the whole link is unchanged; the lever is translator coverage (`Bytes` parameters, module
calls, `for` records, enum payloads, `Result` patterns).

`release-68e80f1e6` was pinned at `a3b77c5` (`710f58e` refroze the lab locks; image
`xld-lab:be7f23be3455cadd`): XSH's #1725 mixes addresses into the accepted-container cache
slots, which cleared the bimodal `donor/many-output-sections` slow mode (the gdb backtrace had
put it in `lowered_value_fits` via `bind_lowered_values_owned`). `hill/perf-columnar` landed
on main at `502f100`; [performance.md](performance.md) records the pin and columnar numbers
(runtime-only x86_64: execution allocation bytes -22.8%, count -30.2%, wall -6.2%; columnar
at the pin: peak -35.3%, bytes -2.2%, count +1.4%, wall -6.3%, output identical) and the
x86_64 and aarch64 matrices at the pin are clean. The next pin was
`release-12ec751eb` (#1731 record-field list sharing and #1734 a 4-way set-associative
accepted cache, which target the columnar allocation count and the rare slow mode of
`donor/relocatable-many-sections2`), pinned at `0306413` (locks `2c51112`, image
`xld-lab:933e2970f881ea6a`): matrices clean on both architectures, `-sections`/-`sections2`
solo 8/8 fast, execution allocation bytes -3.06% x86_64 and -0.93% aarch64, count -0.98% and
+0.01%, peak +2.96% and +2.15%, output identical; wall and CPU ticks were re-recorded under
host load and are not comparable ([performance.md](performance.md)). The pin `release-34d13701b` (#1773/#1772/#1771/#1777/#1778) followed at `66ee15b` (locks
`b392fad`, image `xld-lab:4f48bd4583b1b632`): both native matrices clean, aarch64 quiet-window
wall 15.86 s (was 16.47 s) and ticks 1,482 (was 1,541), allocations unchanged, output
identical; x86_64 deterministic rows unchanged with wall/ticks recorded under host load
([performance.md](performance.md)). The native translator at that pin compiles 1,117 of 1,459
functions (74.42% profile-weighted, 3.0x wall, RSS -29%) — [performance.md](performance.md) and
`evaluation/native/README.md`. The pin `release-ed6672896` (#1775 StmtLoop, #1776 list concat,
#1781 strmatch, #1764 native-kit relocation proof, #1774 store path, docs) followed at `b72b206`
(locks `276130c`, image `xld-lab:1c981fba41f37876`): both native matrices clean, quiet-window
perf re-recorded on both architectures (aarch64 wall 15.11 s / 1,436 ticks, x86_64 36.61 s /
3,341 ticks, allocations and output identical), and the translator compiles 1,220 of 1,459
functions (83.00% profile-weighted, 4.0x wall, RSS -34%) — `evaluation/native/README.md`. The
six-kernel Rust-parity quality ratchet (`conformance/quality.tsv`, `make quality`) has its quiet
baseline at XSH `ed6672896` and reports `native_vs_baseline` per kernel; the owner steering of
2026-12-28 (generic native-to-interpreted calls for unsupported callees, with `apply.relocated`
and its transitive demangler dependency as the motivating workload; code-quality emphasis) is
recorded below. The pin `release-93c3c8301` (#1792 codegen lane, docs) followed at `4dd4baa`
(locks `57840c3`, image `xld-lab:6c7a4a6bddd3b2da`): both native matrices clean, perf
re-recorded on both architectures (aarch64 wall 15.51 s / 1,525 ticks, x86_64 36.73 s / 3,790
ticks at host load 9-12 and 5-6 — wall/ticks within host-state noise of the previous pin's
rows, allocations and output identical; `performance.md`), translator 1,220 of 1,459 functions
(83.00% weighted); the quality baseline is re-recorded at this pin with the codegen lane. The pin
`release-dab860e79` (#1793 generic hybrid boundaries behind `--hybrid`, #1796 translator leaves)
followed at `5cebcc0` (locks `595527e`, image `xld-lab:20f569cce2034fb5`): both native matrices
clean, x86_64 quiet-window perf 32.29 s / 3,074 ticks (was 36.73 s / 3,790; allocations and
output identical), aarch64 recorded after the sentry window (`performance.md`); default
translation 1,270 of 1,459 functions (86.07% weighted), `--hybrid` 1,352/1,459 (98.99%),
and the hybrid-compiled linker passes the admitted matrix on x86_64
(`evaluation/native/hybrid-conformance-x86_64.tsv`) with the first hybrid self-profile recorded
(`evaluation/native/hybrid-profile-1f62.txt`: `version/assign.assign` 43.1% and
`apply.relocated` 25.9% of stops, leaves `Vec<LoweredValue>::clone` / `memcpy` 77%, the round-3
codegen target). The pin `release-351069fe4` (#1798 + #1806 codegen rounds 2-3, #1800, #1803)
followed at `34a771f` (image `xld-lab:164cb92e1a3da0b0`): x86_64 matrix clean, perf 30.08 s /
3,050 ticks, quality baseline re-recorded (search 11 ms, merge 14 ms; native/Rust 2.8x on both),
and the round-3 lane closed the profile's two hot spots (assign 43.1% -> 0/104 stops, relocated
25.9% -> 4.8%; hybrid fixture 1.73/1.78 s wall vs 33.9/35.8 s interpreted, ~20x; phases all
under 0.4 s; whole-program gate default + hybrid OK; `evaluation/native/README.md`). The pin
`release-7455894643` (#1804 `net.wait_any`, #1805 guest-memory ownership, on top of #1806/#1800/
#1803) followed at `1eb9447` (image `xld-lab:ba1bb90d79832760`): both native matrices clean,
x86_64 perf 32.22 s / 3,125 ticks at load 5-9 (within host-state noise of 30.08 s / 3,050),
aarch64 quiet-window perf 15.55 s / 1,472 ticks at load 4.7-5.1 (supersedes the load-caveat
18.50 s / 1,740), allocations flat (within 0.02%) and output identical, quality and coverage
baselines re-recorded; ARM64 hybrid conformance qualified
at the previous pin (both architectures 559/559 and 513/513 in-gate cases pass with the hybrid
linker). The pin `release-866a71b52` (#1810 warm prepared-cache work, #1812 docs) followed at
`931fddc` (locks `639064f`, image `xld-lab:a8529767156a9a89`): both native matrices clean,
x86_64 perf 32.57 s / 3,129 ticks at load 3-5 (allocations -0.36% bytes / -0.37% count, peak
-0.71%), aarch64 quiet-slot perf 15.89 s / 1,493 ticks at load 2.9-3.6 (allocations -0.25% /
-0.19%, peak -0.64%), output identical, quality baseline re-recorded (search 14 ms, merge
12 ms; not load-inflated), coverage header at `4f9759c`/`7b8199fdc`: 1,270 functions. Then
`release-df05e890c` (#1815 signal relay, #1820/#1821 runtime profiler, #1813 Crabc pin,
#1822) at `c7cb491` (locks `a456528`, image `xld-lab:7d510da222244a32`): both matrices clean
(x86_64 433/433 · 36/36 · 36/36 · 54/54, aarch64 395/395 · 36/36 · 36/36 · 46/46), x86_64
perf 29.18 s / 2,889 ticks at load 8 (allocations **-5.2% bytes / -6.7% count**, peak
-5.2%; the memory round) and quality re-recorded; the aarch64 perf row stays `866a71b52`'s
until a quiet slot (attempts at load 10-20 were ~1.8x inflated and reverted); coverage
header `c7cb491`/`df05e890c`: 1,273 functions. Then `release-7c7137dd1` (#1819 record
construction) at `c0e7ced` (locks `0f3c642`, image `xld-lab:cb1dd505a5154b58`): both matrices
clean; x86_64 perf re-recorded at load ~4–9: 32.96 s / 3,157 ticks, allocations
6,875,498,142 B / 27,805,750 count (−12% count, +1.1% bytes vs df05 — #1819), quality
re-recorded; aarch64 perf re-recorded in a short quiet slot (in-VM load 4–5): 16.22 s / 1,504
ticks, allocations 7,307,183,747 B / 29,486,257 (−3.7% / −16.5%), peak 213,611,718 (−14.4%),
output identical. Then `release-72cf45b24` (#1829 XSH-741 memory, #1835 Ground-check wall fix,
#1833/#1836 native-lex step 3a+3b, #1832 macOS fd fix, #1834, #1831; Crabc 9e3b3d6c) at
`091b78b` (locks `aa8fe84`, image `xld-lab:f96f026113791b92`): both matrices clean; x86_64
perf re-recorded at max load 12: 34.41 s / 3,475 ticks (+4.4% / +10% vs 7c7 at load 4–9, host
noise), allocations 6,685,130,017 B / 27,393,065 (−2.8% / −1.5%), peak 142,337,262 (−28.7%),
output identical; quality re-recorded; coverage header `091b78b`/`72cf45b24`: 1,278 functions;
hybrid at the pin 1,368/1,465 compiled (63 sites / 31 functions) with `dynamic` 3.35 → 1.58 s
(−53%), `gc` 180 → 120 ticks, w1 phase total 12.25 → 10.0 s and peak RSS 1.05 GB → 774 MB
(−26%); the aarch64 perf row stays 7c7's (no quiet window: records at in-VM load 7–9 and 13–15
were 2–3x inflated and reverted; allocations 7.082 GB / 29.0M (−3.1% / −1.7%), peak 150.0 MB
(−29.8%), output identical). Memory round at the pin (`a731256`): `relocate_and_pack` and an
early relocation-table clear before serialize cut the w1 hybrid peak RSS 775.0 → 766.4 MB
(−1.1 %; byte-identical output; phase RSS table and the probe attribution in
`evaluation/buildlib/README.md`); the rest is runtime-side (Vec→Arc in `bytes.zero`, interpreted
`build_report` frames, allocator page retention). Hardening gate (owner steering 2026-12-30; `bec088b`,
`56915d6`, `07e4a70`, `e61b032`): a static Executable now gets the donor's RELRO layout (the
relro-aware order and `relro_enabled` in `src/layout/arrange.xsh`, `.relro_padding` after a
trailing `.tbss`), so the two static-Exec receipts (aarch64 `fz`, `xgit`) come out
`compare.xsh` equivalent semantics; `dev/lab/verify.xsh` checks RELRO coverage/alignment/padding,
BIND_NOW and static-PIE tables on every judged image (`verify-controls.sh` mutates each rule);
the `hardening` unit gates `canary`. aarch64 fleet rows re-run with the fix (xsht, stuff, jaq,
fz, xgit; interpreted xld): xld −0.32 % to −2.37 % smaller on all but jaq (+0.53 %), all
`verify.xsh` clean, smoke identical. Then `release-cca95d9c2` (native-lex steps 3c/3d, utility and
native-kit integration, Darwin release split) at `2dafa05` (locks `d40af15`, image
`xld-lab:28cdadb915d69262`): both matrices clean; x86_64 perf 36.21 s / 3,383 ticks at load 8–26,
aarch64 perf 15.71 s / 1,499 ticks in a quiet slot (in-VM load 1), allocations and output
identical; quality re-recorded at load 18–29; coverage header `2dafa05`/`cca95d9c2`: 1,280 of
1,467 functions (87.25%, 87.41% weighted); hybrid at the pin 1,376/1,467 compiled (65 sites / 30
functions); the Darwin pair moves to 7090295ae0 (cca95d9c2 has Linux assets only; its Darwin build
is queued in the separate release-darwin workflow). Then `release-9dd90cb10f` (M3, 19 assets:
darwin.hv Hypervisor.framework module + #1908 hv test fix, verified executable-byte cache,
#1905/#1901/#1904, on top of 8303f25fb's #1857/#1852/#1849/#1887) at `4bcb1de` (image
`xld-lab:4dada226fed03269`, aarch64 perf `21713c4`): `make check` 968, aarch64 matrix 395/395 ·
36/36 · 36/36 · 46/46, aarch64 perf 15.00 s / 1,400 ticks (allocations −0.19 %/−1.96 %),
hybrid package 1,376/1,467 (65 sites / 30 functions), arm64 complete XSH link 5.27–5.37 s /
639–642 MB peak RSS (output `a0052a84…`, `compare.xsh` equivalent to mold), translation latency
~9–11× faster than cca95d9c2 (1.29 s vs 12.35 s default); x86_64 on threadripper: lab rebuilt
(lock confirmed), matrix 433/433 · 36/36 · 36/36 · 54/54, perf 44.98 s / 4,143 ticks at load
17–21 (load-inflated; allocations −0.19 %/−1.74 %, peak flat, output identical), quality
re-recorded (search 18 ms native), coverage 1,280/1,467 (87.25 %, 85.40 % weighted). Then `release-07c42cdad` (#1944 XSH-777
recursive functions compiled, #1948, #1946 XSH-784, #1943 XSH-778, #1939/#1940/#1936/#1937/#1938
and the xsht test-impact series) at `b2df721` (image `xld-lab:53dca24064aed4ed`, x86_64 perf
`434223e`, quality `7a4a786`, coverage `d86beaf`): `make check` 968, both matrices clean
(x86_64 433/433 · 36/36 · 36/36 · 54/54, aarch64 395/395 · 36/36 · 36/36 · 46/46), x86_64 perf
44,981 → 55,980 ms at load 17–21 → 24–43 (load-inflated; allocations flat, output identical),
quality re-recorded (search 18 ms native), coverage **1,395/1,467 (95.09 %, 99.26 % weighted)**
and hybrid **1,430/1,467 (228 sites / 78 functions)**; aarch64 perf ratchet passed at in-VM
load 2.5–3.3 (not recorded; the 9dd90cb10f row stands). The
Buildlib integration experiment (workloads: complete XSH runtime link, Crabc static PIE,
fleet binaries) is recorded in `evaluation/buildlib/README.md`: the xgit CLI dual-link and the
complete XSH runtime link (xsh product, x86_64 musl and Crabc) and the five defects they
found (`5cbb7b9` non-ALLOC OS-specific section admission, `1b8699b` RELRO closed at `.tbss`,
`d3f76b0` segment memory-size check, `4f9759c` merged-section entry picked by the addend
offset like the donor, `44168a9` relaxed TLS sequence call reported before the undefined
check). The complete XSH product now links with xld: 41,880,720 B vs mold 42,919,864 B
(musl) and 42,411,624 B vs 43,468,792 B (Crabc), verify/smoke equal; xld hybrid 177 s /
173 s against mold 11.0 s / 9.6 s (through the argv-loop harness; direct exec and mold
`--no-fork` below), ICF 86-89% of CPU, RSS 1.16 GiB vs mold's 0.22 GB `--no-fork` (7-10 MiB
was the fork parent; corrected in 2026-12-29 evening).
The conforming whole-program gate (`evaluation/native/wholeprogram.sh`)
is wired into XSH's native-lex CI as the `native-xld` job. The evaluation lane's numbers are
in `evaluation/bald/README.md`. The `native-coverage` lane measures profile-weighted native
compilation coverage of the unchanged linker (`evaluation/native/coverage.tsv`, `sh
dev/native-coverage.sh pins`): at pin `68e80f1e6` 334 of 1,459 functions compile (22.9%) yet
only 5.40% of exclusive time is in compiled functions, and the ranked admission gaps begin
with `Bytes` parameters (27.3 s exclusive), module-qualified calls (17.8 s), comprehensions
(14.9 s), `ExprBytes` (8.0 s), `ExprPipeline` (6.2 s) and `StmtMatch` (5.7 s); XSH owns the
translator work, xld re-measures end to end after each tranche.

Owner steering (2026-12-28): after 83.0% profile-weighted coverage (1,220 of 1,459 functions at
`9b3c10150`, 4.0x wall, RSS -34%, byte-identical), the operator asked for **generic
native-to-interpreted calls for unsupported callees** as the next compiler capability — an
otherwise compilable relocation kernel (`apply.relocated`, blocked transitively by the
recursive C++ demangler on an uncommon path) should not stay interpreted. It is a generic
hybrid-execution boundary (verified native-to-interpreted calls, error propagation, resource
semantics, bounded interruption, call-depth limits, crossing counts and overhead measured,
interpreter/native differential qualification), not a linker-specific exception; XSH scopes
and owns the boundary, xld supplies the motivating workload (`evaluation/native/README.md`,
"Hybrid execution evidence") and re-measures crossing counts and overhead once it exists. In
parallel: keep closing genuine translator gaps and shift optimization capacity toward
generated code quality (typed arithmetic, container access, polling overhead) using the
evaluation/native/quality Rust-parity kernels (`conformance/quality.tsv`, `make quality`) and
the whole-program xld gate, recording measured deltas as codegen work lands. No
linker-specific compiler exceptions, PGO or safety-semantic relaxation. Both lanes landed on
XSH master on 2026-12-28 and were measured on the unchanged linker: the codegen lane (#1792,
`93c3c8301`) roughly halves the native/Rust gap (ratchet search 102->65 ms, merge 78->59 ms;
larger-count slopes 1.80x-2.72x: search 1.80x, adler 2.16x, wordmix 2.72x, listsum 2.15x,
elfread 2.00x, merge 1.88x; `evaluation/native/quality/README.md`), and the hybrid boundary
(#1793, `5f61f6097`, opt-in `--hybrid`) admits `apply.relocated` and its demangler chain:
1,307 of 1,459 functions compiled (96.33% profile-weighted), fixture 5.2 s wall against 9.8 s
non-hybrid native and 44 s interpreted (output byte-identical), native->interpreted boundary
52,961 calls / 1.6 s (~30 us per call); the only top-25 interpreted function left is
`merge.collect` (nested store), and the next unlock list is a checked or compound store,
block-without-value, recursion, record-target-not-key-value (`evaluation/native/README.md`).

### Campaign phase: native-execution-led optimization (owner steering 2026-12-29)

The 2026-12-29 owner review accepted the hybrid execution result (1,352 of 1,459 functions and
98.99% profile-weighted coverage with `--hybrid` at `dab860e79`; native->interpreted boundary
52,961 -> 2,531 calls; fixture ~7.2x faster than the interpreter in user CPU, RSS -34%,
byte-identical output) and the #1792 codegen gains, and directed the campaign from coverage-led
to **native-execution-led optimization**:

1. **Profile the hybrid executable itself** instead of historical interpreter profiles:
   establish a fresh phase- and function-level profile of the hybrid-compiled linker,
   attribute remaining CPU time, allocations, runtime crossings and memory overhead, and use
   it to prioritize generic compiler and runtime improvements (concrete findings go to XSH;
   no linker-specific exceptions).
2. **Full interpreter-versus-hybrid conformance qualification on AMD64 and ARM64** using the
   existing admitted matrix: output correctness, diagnostics, interruption guarantees and
   resource semantics (the hybrid compiler revision is newer than the pinned toolchain —
   note the pin state in the receipt).
3. Continue the Rust-parity code-quality campaign (`conformance/quality.tsv`,
   `evaluation/native/quality/`), emphasizing larger-count paired benchmarks and typed
   container/byte-processing performance.
4. Pure XSH, no PGO, no linker-specific intrinsics, no production linker substitution.

Status and receipts: `evaluation/native/README.md` (profile, qualification) and
`evaluation/native/quality/README.md` (ratchet/slopes); pin state in `tools.toml`.

### Buildlib integration experiment (non-production; owner steering 2026-12-29)

The 2026-12-29 owner review accepted the native-execution results and directed the next
frontier beyond the runtime fixture toward **real fleet link workloads**: a non-production
Buildlib integration experiment linking real products with xld as the candidate and mold
3.1.0 as the production linker and comparison oracle. Production substitution stays gated:
xld is an explicit per-task linker on a disposable clone (compiler-driver adapter, no global
symlink), never a default, and mold/lld rescue stays explicit and recorded.

Workloads, in order:

1. **Complete XSH runtime link** — the XSH runtime link set as the dist link line defines it
   (native-static-libs/rlib archives and flags, with Crabc's sealed static product and the
   stock-musl fallback), linked from ordinary ELF relocatable objects (the `dist` fat-LTO
   bitcode is not admitted), then run and smoke-tested against the mold-linked product.
2. **Crabc-linked binaries** — static PIE products against the pinned Crabc static libc
   (`rcrt1.o`, `crti.o`, `libc.a`, `libcrabc-builtins.a`, unwind, `crtn.o`) on x86_64 and
   aarch64, compared with the mold-built product.
3. **Representative fleet binaries** — real fleet Rust binaries that normally go through a
   compiler driver: xgit (first), xsht, stuff.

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

Original plan:

1. **Attribute inside `icf.fold`** on the workload-1 musl bundle (`~/fleet-link/w1/run.sh
   measure musl`): `visibility_of`/`compute_taken`/`collect_fdes` vs `key_of` (the
   `section.data.hex()` keys and per-relocation `f" o … k … {text}"` strings) vs `refine`
   (rounds count, per-round `f"{colors[i]} …"` string keys, candidate count). Either via
   temporary `XLD_TIMING`-style marks or the XSH native profiler (#1820) / the GDB sampler on
   the hybrid xld. Acceptance: parts sum to the `icf` phase and name the dominant term.
2. **Pre-filter by content before building edge keys**: the only sections that can fold are
   those whose content (bytes + flags, by a byte hash with byte comparison on hash hits; the
   repo has `src/codec/xxh64.xsh`) occurs more than once among candidates. `key_of` then
   runs only on duplicate-content groups, and `key_of`'s fixed key uses the content hash, not
   `section.data.hex()` (a 2x-size string per eligible section).
3. **Partition refinement only inside classes**: after the initial key classing, singleton
   classes cannot split; refine each multi-member class independently (neighbors' colors stay
   global), which bounds the rounds by the class diameter instead of running every round over
   all candidates. Replace the per-round string keys with a 64-bit hash of the
   color/neighbor-color sequence checked against the actual sequence on collision.
4. Guards: output byte-identical to the current link on the workload-1 bundles (xld musl
   `3818e016…`, Crabc `790dcb81…`, xgit `fe6387df…`), `make check` (tests/resolve/icf_test.xsh),
   both native matrices, and the fixture perf/quality ratchets unchanged. Target: the hybrid
   link of the XSH product goes from ~173 s (ICF 147–156 s) to ICF in the low single seconds,
   leaving the other phases (all < 4 s) as the cost.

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

### Known gaps to carry into later units

- `__rela_iplt_start` and `__rela_iplt_end` are absolute zero: STT_GNU_IFUNC is not implemented.
- The merge pass adds the AMD64 displacement width back to an executable section-symbol PC-relative addend (`addend + pc_bias`) before picking an entry; a data relocation uses its addend directly. An instruction with a trailing immediate folds that immediate's width in too (`movl $7, c+4(%rip)` has addend -4 and bias 8), which the width-only bias does not see. GNU ld 2.45.1, LLD 23.1.7 and mold 3.1.0 (54645248 and locked 8293c8b8) map only the addend, so the explicit reference's result depends on their merge order; ticket XLD-2 records the repro evidence.
- `xld` records per-phase timestamps, CPU ticks and RSS/HWM when `XLD_TIMING` names a file ([`performance.md`](performance.md)); the paired ratchet harness is `make perf` / `make perf-record`, and `emit` is split into `relocate`, `pack` and `emit`. Wall time and RSS are context-only until a quiet-host gate exists. `.gcc_except_table.<symbol>` sections already merge into one `.gcc_except_table` output section as mold does (the fixture output shows the same merged section in both linkers).
- Standards gate `e359f28..89358a3` ran with a fresh River DeepSeek reviewer (verdict must-fix, 20 grouped findings). Disposition: not applied where the repository's own contract wins — donor-worded exit status 1 and refusal text (`tests/ladder/common.inc`, `src/cli/arguments.xsh`), `--help` refused by name, `Str` paths in `Request`, flat `LinkError` messages, and table-driven CLI dispatch are deliberate, documented shapes; signal handling in `src/main.xsh` and atomic staging wait for an XSH signal API; `dev/` shellcheck disables, `sh -c` wrappers and the deleted `dev/check.sh` cases-table validation (including duplicate-row detection in `dev/score.awk`) are follow-up hardening. Remaining findings are tracked here for the next standards pass.
- The commit `e704d4c` is titled as a documentation change but holds the judge and the first linker; the commit after it says so.

### For the owner

Ticket [XLD-1](../work/tickets/XLD-1.json) records the held steps as an owner hold.

- Decided: `--repro`, `--chroot`, `--gdb-index` and `--icf` are in scope. They are ordinary linking features that need no other program. `-run` is out of scope: it starts another program with the linker substituted, which the agent contract forbids. xld refuses it by name, and `conformance/cases.tsv` excludes its four donor cases with that reason. Before that decision the static totals were 50 and 58.
- 2027-01-02 03:19Z, CoS steering acting for the owner, answered XLD-1/held-units: XLD-1 is unblocked ("move xld past isolated qualification"). Recorded in `work/decisions/xld-1-held-units.json` and `work/tickets/XLD-1.json` without reading more into it than the steering says.
- Under that answer: `crabc-static` is qualified against the sysroot XSH release `07c42cdad` names (see `Crabc static qualification`). `crabc-dynamic`: the same Crabc release publishes a dynamic archive with `ld-crabc-<machine>.so.1`, `libc.so` and CRT, but its `dynamic-product-state.json` says `campaign_complete: false`, `allocator_promoted: false`, so it stays blocked on crabc's upstream qualification. `buildlib`: no xld provider exists there (it links mold or ld.lld); integrating xld changes another repository and is not done here. `canary`: `hardening` and `crabc-static` pass, but buildlib is not integrated and measured links are ~48-58x mold wall time on workload 1 and ~5x on workload 2 lua, far from the 0.8x canary target. `self-host`: Buildlib workload 1 links the complete XSH runtime with xld on both targets and the outputs run; the canary gate and, for full source bootstrap, XSH native/AOT object emission remain. `macho`: separate track, still needs owner scope. Production substitution and graduation remain blocked.
