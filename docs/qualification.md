# Qualification

What must hold before anyone relies on xld. How work is done day to day is in `hillclimb.md`.

## Authority hierarchy

When references disagree, the higher entry decides and a lower one never overrides it.

1. ABI specifications (ELF gABI, x86-64 psABI, AArch64 ELF ABI) — normative correctness.
2. Actual Linux kernel and loader behavior — executable ground truth.
3. GNU ld and LLVM LLD — compatibility and disputed semantics.
4. mold 3.1.0 at the locked SHA — primary donor and practical regression oracle.
5. Bald (pinned research reference) and Wild — independent differential tests and performance frontier only; never a correctness donor or a replacement oracle.
6. xld Lean specifications — executable formalization of the admitted contracts.

## Correctness contract

Primary differential oracle mold 3.1.0 at locked SHA. Secondary independent lld and GNU ld (pin exact version/checksum during B0), ELF psABI and actual loader/runtime behavior decide disputed behavior. Bald and Wild are independent differential tests and an aspirational performance frontier, not donors or oracles. mold is not infallible; a known oracle bug gets minimized and separately documented. Port selected upstream tests with MIT/third-party notices; keep external reference commands independent of xld. Never choose an oracle after seeing a failing result. Compare exit status, semantic diagnostics, resolved symbols/visibility/version, relocation values, section/segment permissions and alignment, dynamic dependencies/interpreter, runtime stdout/exit/ABI/unwind and ELF structure; do not require mold's byte layout unless specified. Require xld byte-for-byte determinism across repeated runs, worker counts, input-identical hosts and hash seeds where profile promises it; preserve declared input ordering when semantic. Independently inspect using readelf/llvm-readobj, buildlib ELF inspector, and executable tests. Do not normalize away differing relocation values or hardening. Record raw and canonical hashes when toolchain legitimately adds metadata.

Build test layers: pure checked field/range vectors; handcrafted and real assembler fixtures; generated small graphs of symbols/sections/relocations with independent simple reference; malformed byte fuzzing with shrinker; upstream test selection; compiler-driver replay; full consumer build and runtime. Fuzz input truncation, extended ELF counts, integer wrap, overlapping sections, cycles, archive name traversal, response recursion, duplicate/undefined symbols, incompatible targets, relocation overflow, malformed scripts and bad notes. Resource limits for input/output bytes, symbols, archive expansion, recursion, steps and work budget; explicit error on exhausted budget. Reject unadmitted relocation, script, flags, LTO bitcode, thin archive or dynamic feature (unless supported in manifest); no quiet skipping. For LTO, distinguish ordinary objects, fat LTO objects and IR-only input; no LTO claims until pinned compiler plugin contract is separately scoped and qualified. No plugin execution from untrusted input by default. Formal pilot: Lean/executable model for checked alignment/range and relocation patch arithmetic, with a small symbol resolution model; prove invariants where feasible, keep proof boundary explicit. Never claim whole-linker proof.

Security gates: hardened profile enforces no overlapping load mappings except valid documented boundary sharing, no W+X PT_LOAD, NX stack, correct RELRO/BIND_NOW for applicable dynamic links, static PIE no interpreter/dependencies, explicit sysroot/loader, no unexpected RPATH/RUNPATH, valid entry/segment ranges, safe publication, compatible GNU properties for CET/IBT and arm64 BTI/PAC where required and supported; test real loader behavior, don't just inspect flags. Keep generic GNU CLI compatibility separate from hardened fleet profile. No private data. Run adversarial test workload isolated and capped.

**Hardening gate.** The security gates are checked on every image the lab judges: `dev/lab/verify.xsh`
rejects a missing, unaligned or short `PT_GNU_RELRO` (it must cover the sections the loader makes
read-only after relocation: `.data.rel.ro*`, `.dynamic`, `.got`, `.toc`, `.openbsd.randomdata`, the
init/fini/preinit arrays and `.tdata`), a region without the `.relro_padding` zero tail or not
covered by a load segment, a `BIND_NOW` request that leaves `.got.plt` outside the region, an
executable stack, a writable-and-executable load, or a static PIE without `.rela.dyn`. A static
Executable gets the same RELRO region and regular section order as the position-independent kinds,
as the donor's default `-z relro` produces. `dev/lab/verify-controls.sh` mutates a good image into
each failure to prove the verifier rejects it, and the `hardening` unit gates the `canary` unit:
the fleet canary requires the fleet receipts to pass `verify.xsh` on both linkers' outputs.
`verify.xsh -- FILE --no-relro` opts out for a link that asked for `-z norelro` (the runtime
fixture and the bald/native evaluation links do).

## Admission and qualification

At B0 create machine-readable manifest: case ID, donor path/revision, feature, target/output kind, required host, tool/sysroot hashes, fixture hash, expectation and exact reason for excluded cases. Freeze per gate before implementation; scope additions versioned, no removing failures to inflate score. All required cases must pass (100%) for relevant static/dynamic gate, with zero unexpected failures; missing tool/host = unqualified, not pass. Fuzz smoke and longer bounded run record seeds/counts/timeouts; no known unexplained crash/hang or invalid accepted output. Independent validator must detect deliberately corrupted relocation, segment permissions, missing archive member and malformed ELF. Native amd64 and arm64 Linux runs for each target; macOS arm64 cross-link allowed but not native execution evidence. crabc and musl cells separate. Report emulated tests separately, not substituted for native gates. Per-gate results include revision, tool receipts, command exit codes, test counts and explicit omissions. A coverage number without denominator is invalid.

**Crabc static cell.** `crabc-static` qualifies the Crabc static sysroot that XSH release
`07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` names in its `dev/crabc.lock`: crabc release
`9e3b3d6cb8670098d07a99885dc77a82e5821e3d`, archives
`crabc-static-<triple>-unknown-linux-musl.tar.xz` pinned by size and SHA-256 in `crabc.lock`
(x86_64 `f71ca9c5…` 2,006,896 B, aarch64 `c3aee4fa…` 1,997,368 B) and the release's
`crabc-sysroot-receipts.json` (SHA-256 `8373423b…`, 672,425 B), whose `libc.a` member list (1,731
x86_64 / 1,733 aarch64 members) the suite verifies member by member. `sh dev/crabc.sh` fetches
and digest-verifies the archive and receipts; the suite extracts the archive inside the lab,
verifies the sysroot manifest, the receipts and every `libc.a` member, and links with the
sealed driver's two static plans: static PIE (`rcrt1.o`, `-static -pie`) and static Executable
(`crt1.o`, `-static`). `sh dev/crabc.sh`
compiles `tests/crabc/` with the driver's flags against the sysroot on each native host, links
every row of `conformance/crabc.tsv` twice with xld and once with mold 3.1.0, and requires
byte-identical xld outputs, `verify.xsh` acceptance of both linkers' images, `compare.xsh`
semantic equivalence or only the known omission of mold's empty static-PIE tables (`.hash`,
`.gnu.hash`, `.dynsym`, `.dynstr`), and identical exit/stdout/stderr behaviour. The Crabc cell
is separate from musl; receipts, revisions, tool hashes and explicit omissions are in
`evaluation/crabc/README.md`. A missing artifact or receipt, an unqualified host or any failure
leaves the cell unqualified.

## Performance campaign

Begin after the unit `static-gate` is accepted; dynamic work follows `dynamic-gate`. Earlier bounded feasibility experiments only on isolated primitives; don't tune an incorrect whole linker. Baseline mold 3.1.0 default and single-threaded, also lld and GNU ld for context. Measure identical input object closure, equivalent flags/output type/hardening/debug, same compiler-produced objects, same filesystem/cache policy, same CPU/thread limit, no concurrent worker contention. Record warm/cold separately; do not flush shared machine caches. Separate process startup, prepared XSH runtime/library steady-state, parsing, symbols, GC, layout, relocation and emission. Record wall time, CPU time, peak RSS, output bytes, input bytes/objects/relocations, faults/I/O, optional allocator metrics. Paired interleaved runs >=7, more near noise, median and p95 (label small sample quantile), raw samples and variance. Native isolated Linux amd64/arm64; macOS arm64 cross-link as separate host. No PGO before XSH Era 4.

Corpus: tiny hello/exit and multi-object C, Rust static PIE with unwind/TLS, large synthetic high-symbol/high-reloc/large archive with sparse selection, XSH runtime link, selected public fleet-sized C/Rust workload, ultimately Chromium-class workload if admitted; debug-heavy and stripped separately. Capture input objects once, same manifests for all linkers. Full build wall time secondary, not a substitute for linker-only comparison. Prevent faster score from dropped debug, GC semantics, hardening or output work. Measure per workload and geometric mean of ratios; no hiding catastrophic outliers.

Targets (aspirational research targets, not measurements), full-link throughput normalized to mold where throughput ratio = mold median seconds / xld median seconds (0.8x means xld <=1.25x mold wall time): 0.25x substrate feasibility; 0.50x competitive implementation; 0.80x fleet canary; 1.00x mold parity; 1.60x Bald-class; 2.00x frontier leadership. Initial fleet canary target >=0.8x geometric mean on representative warm static links, no representative link >2x mold wall time, peak RSS <=1.5x mold; tiny link startup and cold paths report separately with explicit acceptable thresholds before canary. Dynamic track same provisional thresholds, require proof before switch. Investigate any large regression even if aggregate passes. No perf-driven weakening of semantics. Ratchet only reproducible wins with full correctness suite and deterministic outputs. Benchmark crabc-hosted XSH against same sysroot/inputs with allocator comparison separately; do not attribute allocator wins to link algorithm.

Optimization order based on measured phase profile: avoid copies and boxed per-field overhead, indexed intern tables, batched parsing, bounded work-stealing/parallel maps with stable reduction, partitioned relocation/output writes, locality/arena lifetime and bulk byte primitives, then safe relaxations/ICF as admitted. Avoid global locks, process-global caches and unsafe aliasing. Incremental parsed-object cache optional only after correctness and cold baseline, keyed by content+format+engine version. Incremental full linking deferred until deterministic invalidation proven. Typed invocation may save spawn/argv cost but must compare same actual work.

## Rollout

**Opt-in comparison linker (principal review 2027-01-02).** xld joins the P0 Crabc consumer
qualification workflow as an **opt-in comparison linker** — bounded Buildlib integration under
[XLD-1](../work/tickets/XLD-1.json), steps [XLD-15](../work/tickets/XLD-15.json) to
[XLD-18](../work/tickets/XLD-18.json) — not as a production linker. **mold stays the production
linker** until the performance, correctness and recovery gates are satisfied and the owner
approves graduation: Buildlib's `crabc_cargo`/`crabc_ld` default to mold and xld is selected only
by an explicit digest-pinned provider option, XSH's `dev/crabc-linker.sh` runs mold, and XTTY
links with mold. The gates are the ones recorded in this document and `docs/roadmap.md`:
dual-link comparison with mold (digests, `verify.xsh`, `compare.xsh`, behaviour) on the consumer
workloads; the performance gate (the 0.80× fleet-canary throughput target is an aspirational
target, measured links remain far from it); exact-green native suites; and the recovery and
cold-bootstrap gate. The default is guarded: `make check`'s purity check forbids xld from
invoking any foreign linker, subprocess or hidden effect, and the Buildlib provider test keeps
mold the default when xld is not requested.


Explicit feature flag on isolated buildlib tasks; dual-link same inputs, compare receipts and run tests. Use separate output dirs; failures surfaced, optional rescue mold is explicit and recorded, never hidden. Canary selected nonessential packages, then XSH runtime build, then disposable Laputa successor boot/rollback and crabc fixtures. Confirm reproducible release build, exact-green native suites, no new linker runtime dependency beyond qualified XSH and no ambient system linker calls. Tier 1 graduation only with owner approval, target matrix qualified, fleet workload closure and performance gate met, independent cold bootstrap/recovery, maintenance owner and rollback drill. Asterinas kernel/boot and dynamic production profiles each need additional gates. No system-wide ld symlink, PATH interception, package manager replacement or removing seed linker as part of this plan.
