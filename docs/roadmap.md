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

## Status

The campaign is running. main holds the judge, the lab for both processors, a linker for static executables, static PIE with musl, static TLS, `-r`, dynamic PIE, shared libraries and `dlopen`, and the static donor pack cases.

### Where it stands

28 of 86 units are accepted, 31 are landed, 21 are pending and 6 are blocked on the owner. `make status` prints this and the recorded passes. Both columns ran natively; the last full refresh was on x86_64 at `67bf417` (`1c9bc19`) and the aarch64 ratchet at `263b378` gained 27 cases, with no recorded pass lost:

| Suite | aarch64 | x86_64 |
| --- | --- | --- |
| Own ladder | 36 of 36 | 36 of 36 |
| Donor, static | 28 of 46 | 34 of 54 |
| Donor, dynamic | 311 of 395 | 259 of 433 |

The dynamic output vertical slice works: ladder 50 (dynamic PIE), 51 (shared library) and 52 (dlopen) pass natively on both processors, and `dynamic-pie` and `shared-library` are accepted. `-pie`, `-shared`, `--dynamic-linker`, `-z now`, `-z relro`, `--hash-style`, `--rpath`, `--soname` and shared libraries as inputs are implemented. Since the first dynamic slice, `thunks`, `pack-scripts` (`PROVIDE`/`PROVIDE_HIDDEN`, `--export-dynamic`), `segment-options` (`src/layout/segments.xsh`), `pack-version-scripts`, `pack-symbol-versions` (`.symver` naming, versioned imports), `pack-relr` (RELR/APS2 packing, relative vtables), `pack-copyrel-plt` (non-PIE dynamic `Exec` output kind, copy relocations, canonical PLT, GOT relaxation) `pack-tls` (TLS relaxation, local-exec validation, dynamic TLS), `section-placement` (`src/layout/placement.xsh`, `section_order.xsh`, `section_start.xsh`: `--image-base`, `--physical-image-base`, `-Ttext-segment`, `--section-start`, `--section-align`, `--section-order`, `--discard-section`, `--shuffle-sections`, `--reverse-sections`, `--unique`, `--filler`) and `pack-needed` (`--dynamic-linker` for non-PIE executables, `--init`/`--fini`, `--audit`/`--depaudit`, `--auxiliary`/`--filter`, `--as-needed` liveness, `-z origin`/`nodefaultlib`/`global`/`initfirst`/`interpose`/`nodump`/`rodynamic`/`stack-size`) landed, along with a layout fix that anchored zero-filled segments at their first chunk (`9cb262e`). `pack-scripts`, `pack-version-scripts`, `pack-relr`, `pack-symbol-versions`, `pack-copyrel-plt` and `pack-section-order` are accepted; the accepted ledger also includes `pack-separate-debug` and the earlier six landed units. `ladder/08-overflow` now passes on aarch64 after the arm64 overflow message was worded as not fitting, like amd64. No gate has been attempted yet: `static-gate` still misses the remaining static donor cases, and `dynamic-gate` still misses most dynamic donor cases.

An early fleet-scale static-link feasibility fixture (`dev/runtime-fixture`, `docs/runtime-fixture.md`) links an independently compiled XSH runtime object closure (1,309 objects, 36.7 MB) and compares `xld` with mold on native aarch64 Linux. Both produce correct, runnable binaries with equivalent semantics; xld takes about 356 MB peak RSS and 26-29 s CPU against mold's 36 MB and under a second on one shared-host sample. Phase timings are not instrumented yet, and the full `xsh` application crate did not finish compiling inside the fixture budget; `docs/runtime-fixture.md` records the minimal repro and upstream artifact proposal. A separate lab substrate-performance lane is characterizing the cost of executing the linker in XSH and owns the amd64 fixture parameterization.

### Resume here

All landed worker branches are merged and retired. `conformance/packs.tsv` splits the archive cases into `pack-archives` and `pack-archives-dynamic` and narrows `pack-static` to its four static cases.

Suggested order:

1. Land the in-flight dynamic packs: `pack-copyrel-plt` (the critical path: non-PIE dynamic `Exec` output kind, copy relocations, canonical PLT, GOT relaxation; many packs' remaining cases need it), `pack-exports`, `pack-needed`, `pack-tls`, `pack-hardening`, `section-placement`, then score x86_64 natively and accept what passes.
2. Remaining donors after those: `pack-dynamic`, `pack-files`, `pack-diagnostics`, `pack-gc`, `pack-icf`, `pack-debug-sections`, `pack-weak`, `pack-strip`, `pack-gdb-index`, `pack-emit-relocs`, `pack-map`, `pack-needed`, `pack-tls`, `pack-thunks`, `pack-gdb-index`.
3. Score x86_64 natively after each group (`coordinating.md`, "Scoring x86_64").

### Known gaps to carry into later units

- `ladder/08-overflow` fails on aarch64 only because of wording. The link is refused, but `src/reloc/arm64.xsh:137` says "is not in [...)" where the rung expects "out of range" or "does not fit", as the amd64 encoder says. `src/reloc/tls.xsh` words it the same way.
- `-r` refuses `--build-id`, concatenates `.eh_frame` as an ordinary section, and refuses a kept relocation into a dropped COMDAT group. The last is common in C++ objects. All belong to `pack-relocatable`.
- `__rela_iplt_start` and `__rela_iplt_end` are absolute zero: STT_GNU_IFUNC is not implemented.
- Linker scripts carrying PROVIDE or VERSION blocks are refused in `src/io/inputs.xsh`; `pack-scripts` and `pack-version-scripts` cover them.
- Copy relocations are refused by name (`needs a copy relocation or -fPIC`) until `pack-copyrel-plt`; a shared library's symbol versions and version scripts wait for `pack-symbol-versions`.
- `xld` has no phase timing instrumentation; the runtime fixture reports total wall/CPU time and peak RSS only. The fixture also keeps `.gcc_except_table.<symbol>` sections separate where mold merges them (output 11.4% larger on that fixture).
- Standards gate `e359f28..89358a3` ran with a fresh River DeepSeek reviewer (verdict must-fix, 20 grouped findings). Disposition: not applied where the repository's own contract wins — donor-worded exit status 1 and refusal text (`tests/ladder/common.inc`, `src/cli/arguments.xsh`), `--help` refused by name, `Str` paths in `Request`, flat `LinkError` messages, and table-driven CLI dispatch are deliberate, documented shapes; signal handling in `src/main.xsh` and atomic staging wait for an XSH signal API; `dev/` shellcheck disables, `sh -c` wrappers and the deleted `dev/check.sh` cases-table validation (including duplicate-row detection in `dev/score.awk`) are follow-up hardening. Remaining findings are tracked here for the next standards pass.
- The commit `e704d4c` is titled as a documentation change but holds the judge and the first linker; the commit after it says so.

### For the owner

- Decided: `--repro`, `--chroot`, `--gdb-index` and `--icf` are in scope. They are ordinary linking features that need no other program. `-run` is out of scope: it starts another program with the linker substituted, which the agent contract forbids. xld refuses it by name, and `conformance/cases.tsv` excludes its four donor cases with that reason. Before that decision the static totals were 50 and 58.
- crabc artifacts, `buildlib`, the canary, self-hosting, Mach-O and graduation stay blocked.
