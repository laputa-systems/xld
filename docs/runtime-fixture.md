# Runtime static-link feasibility fixture

An early, coarse check that xld can statically link an independently compiled XSH runtime object
closure on native aarch64 Linux, and that the result matches mold semantically and at run time.
It is a feasibility gate, not the performance campaign: one run per linker, with wall/CPU time and
peak RSS recorded, and no tuning.

## Inputs

The object closure is produced without xld from the pinned XSH checkout and the pinned Rust
toolchain in the XSH test image (`sha256:b95d844cc19c1534c80a0ee1908537fca29b9f972cf1dce8d36491669491d80f`):

- XSH commit `8f648bcc3551b26326f8e20861a6cd7dae66917b`, read-only.
- rustc `1.102.0-nightly (5b7b37aef 2026-11-08)`, target `aarch64-unknown-linux-musl`.
- Cargo profile `verification` (opt-level 2, LTO off, codegen-units 64, no debug info), rustflags
  `-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=generic -C target-feature=+aes,+sha2,+crt-static`.
- The precompiled `std`/`core`/`alloc`/`compiler_builtins`/`unwind` rlibs from that toolchain.
  `-Z build-std` and the XSH distribution `dist` profile (fat LTO) are not used, because LTO
  objects are bitcode and the fixture needs ordinary ELF relocatable objects for both linkers.

### Closure and full-application blocker

The fixture first attempted the full `xsh` application crate:

```
cargo build --locked --offline --profile verification --target aarch64-unknown-linux-musl \
  -p xsh --no-default-features --features "xsh/net xsh/ssh xsh/tools xsh/allocator-bun" --lib
```

Its dependencies compiled in about two minutes, but `rustc --crate-name xsh` alone ran for over
25 minutes wall (over 2h15m CPU across its codegen threads) and had emitted only 13 complete
codegen units (14.4 MB) of 64 (the host reference `libxsh` rlib has 64 objects totaling 58 MB).
The preparation was stopped there to bound the fixture; this is a compile-time/resource blocker
on the shared host, not a toolchain refusal. The full application closure is therefore not in
this fixture.

Instead the fixture compiles the repository's XSH runtime crates independently with the same
pinned toolchain, profile and flags:

```
cargo build --locked --offline --profile verification --target aarch64-unknown-linux-musl \
  -p xsh-archive -p xsh-fs -p xsh-root -p graviola-cpu -p xsh-allocator -p xsh-registry --lib
```

The closure includes `xsh-codec` (a dependency of `xsh-archive`), the crates' transitive Rust
dependencies, the precompiled Rust std rlibs, `crtbegin.o`/`crtend.o` and the toolchain's
`self-contained/libunwind.a` objects. `dev/runtime-fixture/entry.rs` is compiled with pinned
rustc against those rlibs and exercises `xsh-archive`/`xsh-codec` and `graviola-cpu` at run time.
An allocating stub (`dev/runtime-fixture/stub.rs`) link captures rustc's synthetic `symbols.o` and
allocator shim object so the entry links the same way a normal Rust executable does. Forced
preparation (`prepare.sh --force`) regenerates the identical manifest. This is a representative XSH runtime
object closure, clearly excluding the `xsh` application crate; see the manifest header and the
blocker above. After preparation it contains 1309 deduplicated objects (36,718,024 bytes;
manifest SHA-256 `3fe693c4f32e23a331c904ed9937b65f331a015f9d5d9b6b608314ac5cdb84dc`), including
the three entry objects (`entry.rs/entry-inputs`: `entry.o`, `symbols.o`, `allocator.o`).

`sh dev/runtime-fixture/prepare.sh --update` builds the closure in the XSH test image and writes
`.work/tmp/runtime-fixture/inputs.tsv` (committed as `dev/runtime-fixture/inputs.tsv`). The manifest
lists every extracted object with size, SHA-256 and provenance; `dev/runtime-fixture/extract.sh`
unpacks each `.o` member of the link closure's rlibs and native archives. `run.sh` verifies the
prepared objects against the manifest before entering the lab.

### x86_64 target

`TARGET=x86_64 sh dev/runtime-fixture/prepare.sh` builds the same runtime crate closure for
`x86_64-unknown-linux-musl` from the pinned image's precompiled x86_64 std (`+aes,+sha,+crt-static`).
Its manifest is `dev/runtime-fixture/inputs.x86_64.tsv` (1217 objects, 35,138,392 bytes), and its
objects live in `.work/tmp/runtime-fixture/objects-x86_64` (the aarch64 objects in `objects-aarch64`). `TARGET=x86_64 sh
dev/runtime-fixture/run.sh` links with `-m elf_x86_64` and `/opt/sysroot/x86_64` and passes the
target to `compare.xsh`. The x86_64 closure was built and measured on the native amd64 threadripper
lab host; the macOS arm64 host only builds and runs the aarch64 target. Two prepares on the pinned
image produced identical bytes; the manifest was refreshed from those runs (the earlier one recorded
1,218 objects from an image state where `crtbegin.o`/`crtend.o` resolved under `self-contained/`).

## Link

`sh dev/runtime-fixture/run.sh` runs in the isolated netless `xld-lab` container for the host
architecture (aarch64 here) with `sh dev/lab/tools.sh check` first. Both linkers get the same inputs
and options:

```
-m aarch64linux -static -e _start --gc-sections -z norelro
--defsym=__isoc23_sscanf=sscanf --defsym=__isoc23_strtol=strtol
/opt/sysroot/aarch64/usr/lib/crt1.o /opt/sysroot/aarch64/usr/lib/crti.o
<all objects from dev/runtime-fixture/inputs.tsv in manifest order>
--start-group /opt/sysroot/aarch64/usr/lib/libc.a /opt/sysroot/aarch64/gcc/libgcc.a --end-group
/opt/sysroot/aarch64/usr/lib/crtn.o
```

`-z norelro` is passed to both linkers so their segment sets are comparable; static hardening
(RELRO) is outside this feasibility check. Mold is the differential oracle; xld runs as
`/opt/xsh/xsh /xld/src/main.xsh -- ...`.

## Checks

- `dev/lab/verify.xsh` passes on both outputs.
- `dev/runtime-fixture/compare.xsh` checks both ELF files independently: ET_EXEC AArch64, entry in
  an executable load segment and equal to `_start`, PT_GNU_STACK non-executable, no W+X load
  segment, no PT_DYNAMIC/PT_INTERP, no remaining relocation/group/symtab-shndx sections, loaded
  section permissions canonicalized across merged sections (`.rodata.*`, `.text.*`, `.data.rel.ro.*`,
  `.gcc_except_table.*`, `.got.plt`), matching PT_LOAD permission/alignment set, same non-PHDR segment kinds/flags, defined
  `_start` and `main`, no undefined strong symbols, and sized symbols within their allocated section.
- Both executables run natively in the lab and print
  `runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0`
  and exit 0.

## Results

Native aarch64 Linux lab run, 2026-12-25, host Darwin 27.3.0 arm64 with Docker Desktop Linux arm64
containers (`xld-lab:89a7affcdcd18ad6`, Alpine 3.25) (shared host; other threads' containers were active during the run). `sh dev/lab/tools.sh
check` passed against `conformance/lab/aarch64.sha256` (mold `39481987...`, musl libc.a `5fcac2...`,
xsh `693c4a...`, xsht `a5e320...`). Command: `sh dev/runtime-fixture/run.sh` (exit 0). Both linkers
received the same command line from `run.xsh`: 1309 manifest objects, 36,718,024 bytes, plus the
sysroot CRT/libc/libgcc shown above.

| linker | exit | wall_ms | user_ms | system_ms | max_rss_bytes | output_bytes | output SHA-256 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| mold | 0 | 3127 | 1 | 0 | 36028416 | 6827608 | `d13d3ccd6a8569894647cc386405bf031588df3ed63cd17d14371fc801406bb7` |
| xld | 0 | 52566 | 28153 | 406 | 356134912 | 7607320 | `f3d8059041064a87b466a5cde958f79b67633d84463efcbb6527aac6311cbdb1` |

Correctness checks all passed:

- `dev/lab/verify.xsh` passed on both outputs.
- `dev/runtime-fixture/compare.xsh`: `equivalent semantics: segments 7 sections 37 symbols 8953
  entry 2237376` (exit 0). Both are ET_EXEC AArch64, no W+X load, NX stack, no PT_DYNAMIC/PT_INTERP,
  no relocation/group/symtab-shndx sections left, matching PT_LOAD permission classes and
  canonicalized loaded-section permissions, matching non-PHDR segment flags, `_start` == entry,
  `main` defined, no undefined strong symbols, and sized symbols within their sections.
- Native execution of both outputs in the lab: exit 0 with identical stdout
  `runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0`.

Observations and gaps:

- xld completes and produces a correct, runnable binary, but the performance gap is far beyond the
  campaign's provisional canary thresholds. On this sample xld's peak RSS is 356.1 MB vs mold 36.0 MB
  (~9.9x, limit 1.5x) and CPU time is 28.6 s vs 1 ms reported for mold. Mold is multithreaded and
  this VM's `getrusage`/shell `time` reports near-zero CPU for it on this workload; wall time was
  3.13 s here and 0.47 s in an earlier run (xld 26.7 s wall / 25.95 s CPU in that earlier run), so
  wall is host-contention sensitive. xld's CPU time is stable at ~26-29 s. This is a single
  feasibility sample, not the paired >=7 campaign measurement.
- xld keeps each input `.gcc_except_table.<symbol>` as a separate output section while mold merges
  them into `.gcc_except_table`; section permissions match but xld's output is 779,712 bytes larger
  (7,607,320 vs 6,827,608, +11.4%). Canonicalizing that name in `compare.xsh` is why semantics pass;
  merging/removing that naming difference is a follow-up for xld.
- Phase timings are not available: xld has no phase timing hook or option, and this fixture does
  not add CLI/schema surface for an early check. Only total wall/CPU time, peak RSS, counts and
  hashes are recorded; a measured phase breakdown needs a dedicated hook or profiling build later.
- The closure is the selected XSH runtime crates, not the full `xsh` application crate (see the
  compile-time blocker above). The entry object and static std/libunwind are linked; no dynamic
  output, PGO, GC weakening or linker selection change was involved.

### Upstream XSH note (not changed)

The only upstream-side friction found is preparation cost, not a language/runtime defect: a pinned
Linux-musl optimized `libxsh` object closure is not published, and local LLVM opt2 codegen of the
`xsh` crate alone exceeded the fixture budget. Minimal repro is the `cargo build ... -p xsh --lib`
command above on XSH `8f648bcc3` with pinned nightly `2026-11-09`. A concrete upstream proposal is to
publish, per pinned XSH release/target, a verified `libxsh` rlib/object-closure artifact (or a dev
build target that emits one without thin/fat LTO) with its rustc/toolchain digests, so link fixtures
and bootstrap checks can consume the real application closure without a 25+ minute local compile.
No XSH repository file was modified.

## Limitations and open gaps

- xld has no phase timing instrumentation; this fixture reports link wall/CPU time and peak RSS
  only. The campaign's per-phase breakdown awaits a measured phase hook or profiling build.
- Peak RSS is `Status.usage().max_rss_bytes`; on Linux a command started by the XSH interpreter
  includes the interpreter's memory floor, so xld's RSS includes the xsh host process.
- A single feasibility sample is recorded, not the campaign's paired >=7 runs; host Docker
  contention can affect wall time. CPU time and RSS are less sensitive than wall time.
- Paired native x86_64 runs on the threadripper lab (lab research report LAB-9, 2026-12-25) gave
  xld 415-419 MB peak RSS and 43.3-51.1 s user time against mold 40.6-41.7 MB, output 384 bytes
  larger; the same substrate attribution is recorded there (68.2 GB allocated for 36.7 MB input on
  aarch64; `is_dead`/`got_relaxation`/`section_address` dominate execution bytes; the XSH
  preparation floor is 209-218 MB cold, 113.8 MB warm).
