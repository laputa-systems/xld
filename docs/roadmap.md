# xld campaign: own native link editing

## Decision and scope

Implement mold's ELF link-editor architecture in XSH with a typed library as the primary interface and a thin GNU ld-compatible CLI. This is an independent product, not a shell wrapper or a literal line-by-line translation. Donor/reference: mold v3.1.0 at 8293c8b8f50c0fddb35cfb02ec1af445732841c0 (MIT; retain notices for adaptations). No rolling upstream baseline. The donor has common/, elf/, macho/, coff/, arch/, cli/, tests/; start with ELF64 little endian only. Its Rust ELF driver uses pass ordering, parallel input parsing, symbol resolution, COMDAT, reachability, relocation/layout and disjoint output ranges. Preserve semantics, not process-global thread pool, process exit, leak-based lifetime model, or all supported targets. mold 3.1.0 has beta Mach-O/COFF; defer COFF indefinitely and Mach-O until ELF product qualifies. macOS arm64 can develop and cross-link ELF now; native ELF execution on Linux required for release qualification.

Host and output are independent dimensions:
- Linux amd64/arm64 musl-hosted XSH first; output ELF amd64/arm64 with explicit musl sysroots. macOS arm64 XSH host cross-links same ELF objects; native macOS host cannot qualify ELF execution.
- crabc-targeted outputs use an explicitly locked installed sysroot, never a guessed loader path or host library. crabc-hosted XSH is a separate downstream runtime/allocator qualification. No glibc product. crabc's current native x86-64 product is unqualified and AArch64 native loader work is paused; preserve its owner policy, do not resume it or claim support by fiat. A missing crabc product blocks that cell, not ELF/musl work.
- Long-term Laputa static PIE default, hardened dynamic PIE/DSO where required; no global linker substitution. Native Mach-O arm64 follows as an opt-in milestone, with separate SDK/ABI, code signing, dyld and runtime gates. No Windows, 32-bit, big endian, glibc, legacy CPU-specific build as routine CI, kernel-wide GNU script parity or in-house compiler as first-phase scope. Kernel/boot linker scripts are a later separately admitted campaign, not implied by userspace success.

## Architecture and ownership

Library boundaries are proposed, not claims about existing XSH signatures. Establish exact exported types against pinned xsht in bootstrap. Use dense typed IDs (FileId, SectionId, SymbolId, ChunkId), checked arithmetic, immutable input buffers/views where available, ordered stable indices, per-invocation context and explicit phase results. Avoid per-byte boxed lists and giant nested dynamic records; no raw host pointers exposed. Separate I/O effects from pure layout and resolution. Do not convert arbitrary ELF byte strings into lossy Unicode.

| Module | Responsibility and donor anchors |
| --- | --- |
| src/contracts/ | Target, LinkRequest, InputSpec, Sysroot, policy, limits, diagnostics, receipts, typed IDs; coordinator only |
| src/io/ | bounded file reads, response files, archives, atomic output; common/{archive_file,mapped_file,output_file,response_file}.rs |
| src/elf/read/ | validated ELF headers/sections/symbols/RELA/groups/notes; elf/{elf,reader,input_files,input_sections}.rs |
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

## Dependency-driven units and gates

Bootstrap B0 is the only global prerequisite: pin all actual executable versions and checksums, fetch donor/tests with notices, create buildlib-compatible task catalog and reproducible local harness, validate xsht API, define minimal common types and test fixtures. Freeze admitted test manifest and explicit exclusions, create failing negative controls. Keep compiler/assembler and oracle executable pins and toolchain/sysroot SHA256 in lock before evidence; no floating dependencies. No need to wait for published XSH if exact locally built pair qualifies.

| Unit | Needs | Deliverable / acceptance |
| --- | --- | --- |
| B0 | — | bootstrap, source provenance, contracts, oracle capture/replay and test runner |
| P1 | B0 | object and archive validation; malformed offsets, counts, overflows, truncation, hostile names |
| R1 | B0 | synthetic symbol resolution/archives/COMDAT, weak/common/duplicate/undefined fixtures |
| L1 | B0 | synthetic layout/alignment/segment model, checked arithmetic, independently verified bytes |
| A1 | B0 | amd64 relocation vectors from ABI plus real assembler objects |
| A2 | B0 | arm64 relocation vectors, branch reach/range and thunk fixtures |
| V1 | B0 | independent reference adapter, ELF structural validator, fuzz generator and shrinker, oracle negative controls |
| E1 | P1,R1,L1,A1,V1 | amd64 freestanding ET_EXEC hello/exit plus cross-object call; link via CLI and typed API, run native |
| E2 | E1,A2 | equivalent arm64 vertical slice and cross-host link reproducibility |
| S1 | E1,E2 | static archives, section GC, COMDAT, merge sections, alignment, relocatable -r where required; real C and Rust fixtures |
| S2 | S1 | static PIE: ET_DYN no PT_INTERP, correct self-relocations/CRT, TLS, unwind, constructors, real musl static binaries, required debug behavior |
| D1 | S1 | DSO/dynamic PIE, GOT/PLT, dynsym/dynstr/hash, RELA, TLS, init/fini, versions, search paths, RELRO/NOW; qualify actual loader |
| Q1 | B0 | independent compiler-driver invocation inventory for musl/crabc/Rust/Laputa; derive supported script/flag manifest, record captured public reproducible workloads |
| Q2 | S1,Q1 | necessary GNU script and response subset, version scripts, archive group semantics, driver option compatibility; fail closed otherwise |
| C1 | S2,Q2 | complete static admitted corpus against musl, two native architectures, macOS ELF cross-host byte equality where same inputs/options |
| C2 | C1,D1 | complete dynamic admitted corpus against musl, execution with selected loader, dlopen/TLS/unwind/version regression |
| C3 | C1 | qualify crabc static sysroot on each owner-approved architecture, pin actual artifact and run its consumer tests |
| C4 | C2,C3 | qualify crabc dynamic loader/CRT with exact installed products; blocked until owner qualifies upstream |
| H1 | C1 | benchmark static scope, generic substrate profiling, parallel implementation with deterministic reduction |
| H2 | C2 | dynamic performance; repeat security/correctness after each optimization |
| I1 | C1 | opt-in buildlib integration on disposable builds; typed request and receipt/cache closure |
| I2 | I1,H1,C3 | isolated fleet canary and native crabc-host runtime cell when available; exact supported profile only |
| I3 | I2 | XSH AOT/own build integration if backend exists; staged self-host/independent rebuild with external seed and rescue |
| M1 | C2 | optional native Mach-O arm64 track; independent donor tests and qualification; no COFF |

Coordinator starts P1/R1/L1/A1/A2/V1 immediately after B0; Q1 can run when a worker frees, or coordinator captures invocations. Synthetic contracts unblock independent lanes; integrate E1 as soon as minimal features land, not when all lane work finishes. One writer per path; hand off only tested commits. In parallel with correctness, verify isolated kernels/measure substrate to identify architectural impossibility, not an optimization campaign. Do not wait for all dynamic work to qualify static scope. D1 and Q2 run in parallel after S1. Track landed vs accepted per host and exact admitted scope.

## Integration and bootstrap independence

Buildlib already has typed CTarget/MakeTask, CProgram/CSharedLibrary, link argv stamps and BUILD_EPOCH, plus verified tool installation. First use explicit per-task xld CLI via a compiler-driver adapter on a disposable clone (driver-specific -fuse-ld/-B/--ld-path verify, no global symlink); then typed in-process LinkRequest API for owned buildlib paths. The adapter must preserve compiler driver CRT selection, argument order and sysroot. Cache keys include engine/runtime version, normalized options, target, all file contents and search-order evidence including absent higher-priority candidates, scripts/response files/archives/sysroot manifest and feature policy. Cache only successful verified output; atomic publish, digest verification, no ambient PATH/toolchain inference. Do not rely on mtimes or only selected files. Buildlib owns DAG, confinement, artifact caching; xld owns link semantics. Prefer independent link invocations over daemon; bounded scheduling uses buildlib job budget; no global lock by default.

crabc owns libc, CRT, compiler helpers, loader and runtime ABI. xld owns build-time object linking and output policy. Test crabc's published static sysroot plus dynamic installed product using its existing consumer/qualification harness, not raw crate build. Validate interpreter path from product metadata, relocation types, TLS model, IFUNC if admitted, init/fini arrays, RELRO, GNU properties, symbol versions and loader lifecycle. Use explicit native images/isolated roots and honor crabc architecture status. Host XSH may use musl while xld targets crabc; crabc allocator/host switch is independent. No duplicate loader; no dependence of crabc bootstrap on unqualified xld.

Seed stage 0 = externally built pinned XSH/xsht, compiler/assembler and mold/lld rescue. Stage 1 = XSH source xld links owned C/Rust objects. Stage 2 = xld links XSH runtime from independently compiled objects (Rust compiler still required), then qualify that runtime running xld. Stage 3 = re-link from identical inputs with successor runtime, compare canonical outputs and behavior, verify recovery with seed. Stage 4 = if XSH obtains qualified native/AOT object emission, link its artifacts directly from typed API, no external linker. Do not claim compiler/assembler independence or fully source-bootstrapped toolchain. Never introduce circular build dependency or remove rescue seed before independent rollback tested.

## Status

B0 active: tool pins, donor manifest and typed ID contracts landed; no linker code. All units pending. Immediate next: B0. Source pins in sources.lock.json are inspection anchors, not verified binary locks. Exact mold donor revision is frozen. No claimed performance, crabc support or fleet changes.
