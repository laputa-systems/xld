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

The campaign is paused, not blocked. Every worker is stopped. main holds the judge, the lab for both processors, and a linker for static executables and `-r`. Next step for a coordinator: read `coordinating.md`, then start at "Resume here".

### Where it stands

24 units have landed, none is accepted, 54 are pending and 6 are blocked on the owner. `make status` prints this and the recorded passes. At the pause:

| Suite | aarch64 (native) | x86_64 |
| --- | --- | --- |
| Own ladder | 29 of 36 | 29 of 36, emulated only |
| Donor, static | 6 of 50 | 0 of 58, never scored |
| Donor, dynamic | 1 of 395 | 0 of 433, never scored |

The x86_64 donor cases run only on a native amd64 host. Their zeros mean that nobody has run them since the linker could link, not that they fail. No gate has been attempted.

### Resume here

Ten units have unfinished or unlanded work on `origin/hill/UNIT`. The branch is also the claim, so `make next` shows them as claimed and `make claim` refuses them. `coordinating.md` says how to check one out. The coordinator has reviewed none of these diffs. The results below are from the native tests named, run on the pushed commit; `make unit` has not been run on them except for `relr`.

| Unit | Branch | State | What is left |
| --- | --- | --- | --- |
| `relr` | `ec1c64f` | finished: its worker reported `make unit` and `make regress` green | review, land |
| `demangle` | `4bf064f` | complete by its commits, 7 tests pass | worker never reported: check the brief's list against `tests/demangle/names.tsv`, review, land |
| `version-assign` | `b7d4d78` | complete by its commits, tests pass | worker never reported: `make unit`, review, land |
| `static-pie` | `e620089` | feature committed; main as of `8241be5` merged, conflicts resolved, never run after that | does not type-check: `src/linker/assemble.xsh:52` has `##` on a function that is not exported, make it `#`. Then `make unit` |
| `tls-static` | `c02dbbf` | feature committed; the last commit is a half-done change to how rewrites are recognised | does not type-check: `src/reloc/apply.xsh:91` must call `rewrites(unit.machine, section.data, entry)`. `b3d9eaa` is the last commit before that change |
| `defsym` | `7b56775` | `--defsym` and `-u` wired through selection, collection and the linker object; 26 tests pass | `make unit` for `ladder/28-defsym`, both processors |
| `static-musl` | `7d49e72` | reads zlib-compressed sections, which the musl link needs first | one failing test in `tests/elf/inflate_test.xsh` (which of two messages a bad stream gets); then the rest of the brief |
| `plt-code` | `f8a9deb` | encoder and 23 tests pass | check the brief's list; commit is a snapshot, not a finished unit |
| `script-inputs` | `5da996c` | code and tests drafted | the tests do not type-check: named arguments and a removed membership method |
| `version-tables` | `08760d5` | code drafted | no tests yet |

Suggested order:

1. Land `relr`, `demangle` and `version-assign` together after review. They touch only their own files.
2. Fix and land `static-pie`, then `tls-static`. Both rewrite `src/layout/arrange.xsh`, so merge main into the second after the first lands. `dynamic-pie` waits for both, `shared-library` waits for `dynamic-pie`, and most donor cases wait for those two. This chain decides how long the campaign takes.
3. `static-musl` and `defsym` at the same time as step 2.
4. The other ready units of `make next`. They build features that need no dynamic output, so that the packs only have to connect them. `section-placement`, `segment-options` and `thunks` all edit `src/layout/arrange.xsh`: start them after step 2.
5. Score x86_64 natively and commit the table (`coordinating.md`, "Scoring x86_64").

### Known gaps to carry into later units

- `static-musl` contains an inflater in `src/elf/inflate.xsh`, and the brief of `compressed-debug` asks for one in `src/codec/`. Land one of them and move it; do not keep two.
- `-r` refuses strip options and `--build-id`, concatenates `.eh_frame` as an ordinary section, and refuses a kept relocation into a dropped COMDAT group. The last is common in C++ objects. All belong to `pack-relocatable`.
- `--gc-sections` does not treat `--init` and `--fini` as roots; `symbol-options` implements those options.
- `__rela_iplt_start` and `__rela_iplt_end` are absolute zero: STT_GNU_IFUNC is not implemented.
- `.comment` and `.debug_str` are not deduplicated.
- Linker scripts and shared objects as inputs are refused in `src/io/inputs.xsh`. The `libc.so` of glibc is a script, so `script-inputs` comes before most dynamic donor cases.
- The review against the coding standards for everything since `e359f28` has not been done. It is due before the campaign is called finished.
- The commit `e704d4c` is titled as a documentation change but holds the judge and the first linker; the commit after it says so.

### For the owner

- Are `-run`, `--repro`, `--chroot`, `--gdb-index` and `--icf` in scope? Their donor cases count in the denominator until decided. `pack-run` currently expects a refusal.
- crabc artifacts, `buildlib`, the canary, self-hosting, Mach-O and graduation stay blocked.
