# Buildlib integration experiment (non-production)

The owner steering of 2026-12-29 moved the frontier beyond the runtime fixture: link real
fleet products with xld as the candidate and mold 3.1.0 as the production linker and
comparison oracle. The plan and its non-production gating are in
[`docs/roadmap.md`](../../docs/roadmap.md) ("Buildlib integration experiment"). This file
holds the receipts.

The fixture ratchet in `conformance/perf.tsv` stays the gated regression signal; the receipts
here are not gates. Production linking stays on mold: xld is an explicit per-task linker on
a disposable clone (compiler-driver adapter, no global symlink), and mold/lld rescue stays
explicit and recorded.

## Method

For each workload both linkers get identical inputs and the same ordered argv:

- **oracle** — mold 3.1.0 builds the product the way the repository's own build would.
- **candidate** — xld (the pinned `release-7455894643` toolchain; `/opt/xsh/xsh
  src/main.xsh -- <argv>` in the lab image) builds from the same argv, through an
  admitted-argument adapter when the compiler driver's link line uses wrapper forms.

Recorded per workload:

- link wall / user / system time and peak RSS, in alternating paired rounds (medians);
- inputs: object/archive count, total input bytes, output size;
- compatibility: output size and SHA-256, ELF semantic comparison (`compare.xsh`),
  refused argv and diagnostics, and run-time behavior of the linked product;
- scaling where the workload admits it: object-count growth and the linker's worker budget,
  plus the synthetic large-archive and high-relocation sweeps.

Argv delivery: the target gets the argv as a list by direct exec, never through a shell
`while read; do set -- "$@" "$line"; done` loop — that loop is quadratic in argc (8.2 s on
x86_64, 9.6 s on aarch64 for ~3,500 arguments) and, because the shell `exec`s the linker,
its CPU remains in the process: `/usr/bin/time` user time and `XLD_TIMING`'s `enter` ticks
(from `/proc/self/stat`, persisted across `execve`) both include it. A single list exec (for
example `python3 -c 'import os,sys; os.execv(sys.argv[1], [sys.argv[1]]+open(sys.argv[2]).read().splitlines())' BINARY ARGVFILE`)
adds no measurable cost; pre-`enter` CPU of the xld hybrid is 0.2-0.36 s.

## Hardening gate

Owner steering of 2026-12-30: hardening parity is a mandatory gate before any fleet canary. The
real-workload receipts had recorded a static Exec delta — missing `PT_GNU_RELRO` and
`.relro_padding` where mold honours `-z relro` — as a structural difference. It was not: mold
applies `-z relro` and its regular section order to every output, and xld's layout did so for the
position-independent kinds and dynamic Executables only. `bec088b` gives a static Executable the
same path in `src/layout/arrange.xsh` (the relro-aware order key and `relro_enabled`), and moves
the `.relro_padding` zero tail after `.tbss` when the zero-filled thread template is the last
chunk of the region.

Probe (arm64 lab, a tiny `clang -static` musl Executable): mold emits `PT_GNU_RELRO` at
0x227768 (filesz 0x40, memsz 0x8898, R), `.relro_padding`, and orders
`.data.rel.ro/.fini_array/.got.plt/.init_array/.got/.relro_padding/.data/.tm_clone_table/.bss`;
xld before the fix had no `PT_GNU_RELRO`, no `.relro_padding`, and `.data` before `.data.rel.ro`.
After the fix `compare.xsh` reports equivalent semantics (segments 9, sections 34, entry
2167392) with the RELRO region at the same address and size (filesz 0x98 — xld folds the donor's
`.got.plt` words into `.got`). A TLS-only static Executable gets `PT_GNU_RELRO` from `.tdata`
through `.relro_padding`, `PT_TLS` memsz 0x20 matching mold.

`dev/lab/verify.xsh` enforces the hardening the loader relies on, for every image the lab
judges (ladder rungs with `XLD_VERIFY=1`, the runtime fixtures, the receipts):

- non-executable `PT_GNU_STACK` and no writable-and-executable `PT_LOAD` (as before);
- **RELRO**: when any writable, allocated, non-empty section the loader makes read-only after
  relocation exists (`.data.rel.ro*`, `.copyrel.rel.ro`, `.dynamic`, `.got`, `.toc`,
  `.openbsd.randomdata`, `.init_array`, `.fini_array`, `.preinit_array`, `.tdata`, and
  `.got.plt` when binding now), there must be exactly one `PT_GNU_RELRO` that is read-only,
  covers all of them, ends on the load-alignment page boundary and is covered by a `PT_LOAD`
  that reaches its end; the zero tail beyond the last real section must be a `.relro_padding`
  `SHT_NOBITS` section ending at the region's end. A static Executable is held to the same
  rules as the position-independent kinds (the donor's `-z relro` default), and `-z norelro`,
  `-z nmagic` and `-z omagic` still opt out in the layout tests;
- **BIND_NOW**: when `.dynamic` asks for immediate binding (`DT_BIND_NOW`, `DF_BIND_NOW` or
  `DF_1_NOW`), `.got.plt` is in the set above and so must lie inside the region;
- **static PIE**: `ET_DYN` with `PT_DYNAMIC`, no `PT_INTERP` and a non-zero entry must carry a
  non-empty `.rela.dyn`.

`verify.xsh -- FILE --no-relro` says the link requested `-z norelro` (the runtime fixture and
the bald/native evaluation links do): a missing `PT_GNU_RELRO` is then allowed, one that is
present is still checked, and the BIND_NOW rule is not applied.

`dev/lab/verify-controls.sh` mutates the donor-linked `good` static Executable into each new
failure (RELRO header removed, memory size below file size, end inside a page, start after its
first section, `.relro_padding` removed, padding short of the page end) and requires every
mutation to be rejected while the good image is accepted; `make controls` runs it in the lab.
`conformance/units.tsv` records the accepted `hardening` unit (`make controls`); the canary in [XLD-1](../../work/tickets/XLD-1.json) requires
it; `docs/qualification.md` states the gate.

## Workloads

Order follows the roadmap: (1) complete XSH runtime link, (2) Crabc-linked static PIE
binaries, (3) representative fleet binaries — xgit first, then xsht and stuff, (4) more fleet
CLIs — jaq and fz.

### Workload 3 first: xgit CLI (x86_64 Linux, musl)

Measured 2026-12-29 on threadripper (shared; load1 30-60 in the first timing pass, 10-16 in the
exact-argv pass), xgit
`bc931321` built offline in `xgit-linux-amd64:latest` (`cargo build -q -p xgit-cli`, target
`x86_64-unknown-linux-musl`, debug profile) with a logging link wrapper that captured the
final rustc link argv: 265 arguments, 228 direct inputs (190 `.o` + 38 `.rlib`,
72,996,454 B) plus search-resolved `-lunwind` (`libunwind.a`, 132,782 B) and `-lc`
(`libc.a`, 2,403,614 B); output 26,312,632 B, SHA-256 `6a4ec125…ad60eb`. Oracle: mold
3.0.0 from the xgit image (donor mold 3.1.0 from the xld lab image as a cross-check: exact
26,312,600 B `4107e950…`, adapted 26,312,488 B `5a373851…`). xld runner: the pinned XSH
`release-7455894643` interpreter (`/opt/xsh/xsh src/main.xsh -- <argv>`); the binary
names and scripts are in `$HOME/fleet-link/` on threadripper, with text copies under
`.work/tmp/fleet-link/` on the Mac (disposable).

| argv | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| exact | mold 3.0.0 | 0 | 26,312,632 | `6a4ec125…` |
| exact | xld (`6b4b2f0`, first run) | 1 | none | refusal: `.deplibs` of type 1879002116 that is not loaded |
| exact | xld (`5cbb7b9`+) | 0 | 25,189,528 | `fe6387df…` (after `1b8699b` too) |
| adapted (`--discard-section=.deplibs`) | mold 3.0.0 | 0 | 26,312,520 | `b2f5537b…` |
| adapted | xld (`6b4b2f0`) | 0 | 25,188,424 | `3c65f3ea…` |

Compatibility findings from the first run, and the fixes:

1. **Refused the exact link on a non-ALLOC OS-specific section.**
   `.../libunwind.a(libunwind.cpp.o): section .deplibs of type 1879002116 that is not
   loaded`: `.deplibs` is `SHT_LLVM_DEPENDENT_LIBRARIES` (0x6FFF4C04), non-ALLOC, in the
   OS-specific range without `SHF_OS_NONCONFORMING`. The donor admits OS-specific sections
   without `SHF_OS_NONCONFORMING` and non-ALLOC user-range sections; xld's non-ALLOC
   admission took only PROGBITS and NOTE. Fixed in `5cbb7b9` (`src/layout/arrange.xsh`
   uses the donor's `known_section_type`; tests in `tests/layout/placement_test.xsh`).
   After the fix xld takes the exact argv, emits `.deplibs` and exits 0.
2. **Invalid GNU_RELRO segment on static PIE with TLS.** The first-run xld output had
   `GNU_RELRO p_filesz 0x2b2f0 > p_memsz 0x6d8`, and TLS `p_memsz` 0x710 (donor 0x78):
   the layout loop closed the RELRO region at `.tbss`, the no-space TLS chunk that stands
   between `.tdata` and `.data.rel.ro`. Fixed in `1b8699b` (`.tbss` neither starts nor
   closes the region; test `a_static_pie_with_tls_keeps_the_whole_relro_region` in
   `tests/static-pie/static_pie_test.xsh`, which fails on the old layout). After the fix:
   `GNU_RELRO p_filesz 0x2ac58`, `p_memsz 0x2b6d8`; TLS 0x40/0x78; `.data` starts on the
   next page after the RELRO region. `dev/lab/verify.xsh` had not caught it; `d3f76b0`
   now requires `p_memsz >= p_filesz` on every program header (rejects the old output as
   `segment 8: memory size is below file size`, accepts the fixed one).
3. **Remaining differences vs mold 3.0.0 (recorded, not defects).** xld emits 3 PT_LOAD vs
   mold 4 (xld keeps the RELRO page and the following data page in one RW LOAD with
   `.data` exactly at `relro.address + relro.memsz`; mold splits at the page); no
   `.relro_padding` output section (mold models the padding as a section; GNU ld and lld do
   not); segment order matches the 3.1.0 donor. The 1,123,104 B size delta (exact argv; 1,124,096 B adapted) is mold's
   synthetic `$got` local OBJECT symbols (6,052 in `.got`) and their names: mold `.symtab`
   20,032 entries / `.strtab` 2,606,347 B vs xld 13,975 / 1,613,799 B. `compare.xsh`
   cannot compare static PIE outputs yet (both fail on ET_DYN, PT_DYNAMIC, `.rela.dyn`,
   `_PROCEDURE_LINKAGE_TABLE_`); a static-PIE mode is a follow-up.
4. **Behavior.** `verify.xsh` exit 0 on both; `--version` and the builtin plumbing smoke
   (`hash-object -w`, `cat-file`, `mktree`, `commit-tree`, `ls-tree`, `check-ref-format`,
   `stripspace`, `var`) exit 0 with byte-identical stdout.

Timing (3 alternating rounds per linker). Two passes:

**Exact argv, xld at `bc61454` (`5cbb7b9` + `1b8699b`; output 25,189,528 B `fe6387df…` for
both xld builds), host load1 10-16:**

| linker | wall median | user median | system median | max RSS median |
|---|---|---|---|---|
| mold 3.0.0 | 0.43 s (0.43 / 0.41 / 0.70) | 0.04 s | 0.01 s | 4.1 MiB (4,160 KiB) |
| xld interpreted (pinned xsh `7455894643`) | 79.85 s (87.98 / 79.85 / 74.62) | 79.32 s | 0.36 s | 452.4 MiB (463,248 KiB) |
| xld hybrid (native-program built from `bc61454`: 1,352 of 1,459 functions, 33 sites in 24 functions, 110,939,320 B; XSH `866a71b52` native-lex, `0a7fcdc96` docs-only checkout) | **5.51 s** (5.47 / 5.51 / 5.61) | **5.30 s** (5.12 / 5.30 / 5.40) | 0.19 s | 472.0 MiB (483,296 KiB) |

All three produce exit 0 and identical output bytes/SHA across rounds. Hybrid against
interpreted: **14.5x wall, 15.0x user CPU**, RSS +4.3%. Hybrid against mold: 12.8x wall,
132x user CPU, 116x max RSS. Outputs per linker are byte-identical; the 1,123,104 B size
delta vs mold is item 3 above.

**First pass (pre-fix src `6b4b2f0`, adapted argv, load1 30-60):** mold 0.71 s wall / 0.08 s
user / 7.6 MiB RSS; xld interpreted 120.15 s / 118.38 s user / 448.8 MiB (169x / 59x).
Those rows stand as the pre-fix record; the exact-argv pass above supersedes them.

Donor mold 3.1.0 adapted rounds (first pass): wall 0.99/0.92/1.34 s, user 0.09/0.08/0.08 s,
RSS 7.6-8.0 MiB.

Scaling signal: 2x the fixture's input bytes (73.0 vs 35.1 MB) took ~2.7x the fixture's
interpreted user CPU (79-118 s vs 30 s) and ~3x its hybrid user CPU (5.3 s vs 1.7 s).

Results are added below as each workload is measured.

### Workload 1: complete XSH runtime link (xsh product, x86_64 Linux musl)

Bundle: the XSH link-hooks bundle (`xld-link-hooks`, XSH master `7b8199fdc7`, rustc
1.102.0-nightly, mold 3.1.0): the full `xsh` binary closure with the dist link args and
build-std, ordinary ELF objects (no LTO), no exclusions; `verification` profile instead of
the dist fat-LTO profile (LTO objects are bitcode). Two libc variants: stock musl and
Crabc's sealed static product (the Crabc closure is built with `--cfg=rustix_use_libc`,
the musl closure without). The bundle's `argv-flat.txt` expands every rlib to its objects
in archive order with `<objects>`, `<libc>`, `<out>` placeholders; both linkers get the
same resolved argv. Oracle: mold 3.1.0 flat relink reproduces `oracle.txt` exactly.
xld candidate: main `4f9759c` interpreted (pinned XSH `866a71b52` in
`xld-lab:a8529767156a9a89`) and hybrid (`package --hybrid`: 1,352 of 1,459 functions, 33
sites in 24 functions, 110,748,456 B). Scripts: `~/fleet-link/w1/run.sh` on threadripper;
text copies under `.work/tmp/fleet-link/w1/` on the Mac (disposable).

#### x86_64 musl

Inputs: 3,446 objects, 105,725,648 B; provider `libc-stock.tar` (`lib/musl/libc.a`
2,403,614 B, `lib/libunwind.a` 132,782 B); argv 3,480 lines.

| linker | exit | bytes | SHA-256 |
|---|---|---|---|
| mold 3.1.0 (oracle, flat relink) | 0 | 42,919,864 | `7315085461172098…15fba7bf` (= `oracle.txt`) |
| xld interpreted | 0 | 41,880,720 | `3818e01673d033a7…e9d935d08` |
| xld hybrid | 0 | 41,880,720 | `3818e016…` (identical) |

xld is 1,039,144 B smaller than mold (-2.42%). Compatibility: `verify.xsh` exit 0 on both;
`--version` and `xshi` smoke (`echo ok`, `print (1 + 2)` → `3`; argv[0] dispatch through a
`xshi` symlink) identical; readelf clean on both. Structural deltas (mold → xld): program
headers 11 → 10 (3 vs 4 PT_LOAD: xld keeps one RW LOAD where mold splits at the page),
sections 36 → 35 (no `.relro_padding`), `.symtab` 1,437,216 B / 59,884 → 1,295,856 B /
53,994 entries, `.strtab` 8.32 → 7.40 MB; merged tables differ in size (`.rodata.cst16`
+14,832, `.rodata.cst32` +3,296, `.rodata.cst4` +584, `.rodata.cst8` +400, `.rodata.str1.1`
+4,601, `.text` -192): the donor picks merged entries the same way, the difference is
layout order/alignment of the merged tables. (At the time of this run `compare.xsh` was
ET_EXEC-only; `008a95a` later taught it static PIE — see the aarch64 section.)

Timing (3 alternating rounds, threadripper, load1 6-45, through `run_argv.sh` — see the
harness note below; the direct-exec numbers are the corrected comparison):

| linker | wall median | user median | max RSS median |
|---|---|---|---|
| mold 3.1.0 | 10.96 s (8.99 / 11.58 / 10.96) | 9.85 s | 6.8 MiB |
| xld hybrid | 176.98 s (176.98 / 235.25 / 175.72) | 175.35 s | 1.16 GiB |
| xld interpreted (1 round) | 511.40 s | 503.79 s | 1.12 GiB |

Harness note: these rounds passed argv through `run_argv.sh`, whose `while read; do set --
"$@" "$line"; done; exec "$@"` loop is quadratic in argc — 8.16-8.38 s wall / 7.77 s user
for 3,480 arguments on x86_64 (9.57 s wall / 9.32 s CPU for 3,471 in the arm64 container).
The shell `exec`s the linker, so its CPU stays in the process: `/usr/bin/time`'s user time
and `XLD_TIMING`'s `enter` line (`/proc/self/stat` utime+stime persist across execve) both
include it. The "pre-link preparation" shown in the phase tables is that loop, not XSH;
mold's figures are that loop plus a sub-second link. Direct exec of the same argv
(`os.execv` over the line list) gives: xld hybrid main `aa722c9`+`10ad892` 13.22/14.49 s
wall, 12.88/14.16 s user, 0.28/0.34 s pre-`enter` CPU, 1,210,396/1,177,664 KB RSS; outputs
identical (`73150854…`, `3818e016…`).

**Mold fork-mode correction (2026-12-29 22:5x).** mold 3.1.0 forks a worker by default
(`--fork`, `mold --help`) and `wait4`/`/usr/bin/time -v` then report only the ~6–10 MB
parent (0.00 s user): every mold RSS/CPU figure in the workload-1 text above (7,652/7,876 KB,
0.19/0.33 s wall with 0.00 s user, 1.06–1.89 s on aarch64) is the fork *parent*, not the link.
With `--no-fork` (one process; byte-identical output) on the same direct-exec argv, x86_64:
musl 1.38/0.61 s wall, 0.68/0.60 s user, 2.42/1.22 s sys (mold is multi-threaded), 219,840/
219,652 KB RSS, `73150854…`; crabc 0.68/0.83 s wall, 0.81/0.62 s user, 2.32/1.66 s sys,
225,592/222,904 KB RSS, `5d60fa2d…`. So the complete workload-1 link is **~10–20x wall and
~4.7x RSS** for xld hybrid vs mold (13.2–14.5 s vs 0.6–1.4 s; 1.02 GB vs 0.22 GB), not ~50x /
~150x. The mold rows of workload 2/3 and the xgit receipt below use `--no-fork` where noted.
aarch64 `--no-fork` (measured 2026-12-29 23:55Z, arm64 container `--cpus 1`, sentry load
~4–5, direct exec): musl 1.54/0.82 s wall, 0.22/0.23 s user, 0.19/0.09 s sys, 207,400/213,572
KB RSS (`1a38089c…`); crabc 1.61/0.80 s wall, 0.27/0.22 s user, 0.21/0.09 s sys,
221,512/223,344 KB RSS (`6e94d1cd…`). So aarch64 mold RSS is ~210–223 MB and wall ~0.8–1.6 s
(wall varies with load on the 1-cpu container); the earlier 10.8 MB rows were the fork parent.

**Quiet-window x86_64 re-measure (2026-12-29 23:24-23:44Z, threadripper load1 6.4-7.2,
direct exec, `/usr/bin/time -v`, `wait4`):** mold `--no-fork` musl 0.30/0.25 s wall,
0.73/0.70 s user, 3.05/3.70 s sys, 247,680/244,448 KB RSS; crabc 0.31/0.28 s wall, 0.74/0.70
s user, 4.25/5.80 s sys, 226,324/222,732 KB RSS (`73150854…`, `5d60fa2d…`). xld hybrid at
main `5997daa` (XSH `05cec99bc` native-lex; `5997daa` only rewrites a construct the newer
native-lex rejected, see below): musl 14.40 s wall, 13.73 s user, 0.37 s sys, 1,027,264 KB RSS
(1 round; a second round at load 30-50 measured 21.0 s), crabc 13.42/11.63 s wall, 12.74/11.24
s user, 0.41/0.38 s sys, 970,600/975,200 KB RSS; outputs byte-identical. Phase table (musl r1):
`enter` 0.32, load 0.32, select 0.70, prepass 0.36, gc 1.72, icf 3.53, merge 0.52, resolve
1.06, dynamic 3.16, resolve2 0.04, layout 0.41, relocate 1.36, pack 0.01, emit 0.29, stamp
0.14, publish 0.13, total 14.07 s. So at current main the complete x86_64 musl link is
**14.4 s vs mold 0.25-0.30 s wall (~48-58x) and ~4.2x RSS** (1.02 GB vs 0.24 GB); the mold
wall figure is its parallel worker; its total CPU (user+sys) is 3.8-4.4 s.

**Native-lex regression found and fixed in this pass.** The xld hybrid at `10ad892`+ (first
built against XSH `7b8199fdc7`) had `layout` 0.47 s, but every hybrid rebuilt after XSH
`05cec99bc` (mem-eff base/c6, w2 `7e1b03d`) showed `layout` 2.9-3.35 s (+2.5 s CPU). Cause:
the `10ad892` rewrite of `src/resolve/unresolved.xsh.references` used
`let entry_index = if sorted != null { (sorted ?? [])[position] } else { position }`, which
the newer native-lex rejects ("an index into a value that nothing holds"), so the function
ran interpreted inside the layout mark; the package log listed `unresolved.xsh.references`
among the 108 interpreted functions (107 at `7b8199fdc7`). `5997daa` rewrites it with a plain
`var sorted = [...]` and `sorted[position]`; native-lex then compiles 1,355 of 1,463
functions and layout returns to 0.41 s.

All rounds exit 0, outputs identical per linker. **ICF was 86-89% of xld's CPU** (156.0 s
of 176.2 s in round 1; interpreted ICF 392.4 s of 505.1 s = 77.7%); every other phase was
under 4 s (select 0.78, gc 2.24, resolve 1.56, dynamic 3.56, relocate 1.57, layout 0.45,
merge 0.52). After the ICF fix (`aa722c9`) the direct-exec musl hybrid spends ICF
3.27-3.58 s of a 13.18-14.45 s phase total (see the roadmap). In the runtime fixture the
same engine spends 1-2 ms in ICF (0-2 ticks of 10 ms); the complete product's 3,446 objects
and many identical functions turn ICF into the dominant cost.

#### x86_64 crabc — a fourth defect, fixed (`44168a9`)

Inputs: 3,388 objects, 105,846,176 B (Crabc closure built with `--cfg=rustix_use_libc`, no
`link-self-contained`); provider `crabc-libs.tar` (`rcrt1.o`, `crti.o`, `crtn.o`, `libc.a`,
`libcrabc-builtins.a`, `libcrabc-unwind.a`, `manifest.json`); argv 3,417 lines.

The exact argv first refused (`4f9759c`):

```
xld: error: undefined symbol: __tls_get_addr
>>> referenced by xsh.d362cfb9c2138deb-cgu.03
>>>               obj00101_xsh-76a573fa3e4d8f8c.xsh.d362cfb9c2138deb-cgu.03.rcgu.o:(_RNvNtNtCsi9cySG3w4CR_3xsh7runtime4eval18append_shared_list)
... >>> referenced 434 more times
```

437 references, all `R_X86_64_TLSLD` + `R_X86_64_PLT32 __tls_get_addr` local-dynamic TLS
sequences (e.g. `SHARED_LIST_FACTS` in `xsh::runtime::eval`); Crabc's `libc.a` does not define
`__tls_get_addr` (stock musl's does). The donor relaxes every TLSLD sequence in a static link
and skips its paired call in the undefined scan before reporting; xld's undefined check ran
before the relocation-time rewrite and reported the call. Fixed in `44168a9`: the rewrite
predicate is exported as `tls.rewritten` and `unresolved.references` skips the call absorbed
by a rewritten general-dynamic or local-dynamic sequence (Amd64); a shared output still
reports it. New test `a_relaxed_local_dynamic_sequence_does_not_report_its_tls_get_addr_call`;
`make check` 958 passed.

With the fix the exact argv succeeds: **exit 0, 42,411,624 B, SHA
`790dcb814661bfad…f151c6e`** (the same bytes the earlier `--warn-unresolved-symbols`
diagnostic run produced, so only the undefined check had blocked it). Oracle mold 3.1.0:
43,468,792 B `5d60fa2d…` (= `oracle.txt`); xld is 1,057,168 B smaller (-2.43%). `verify.xsh`
exit 0 on both; smoke identical (`xsh 0.0.1 (7b8199fdc…)`, `xshi` echo ok / `print (1 + 2)`
→ 3, `xsh --no-config` refused the same way). Structural deltas vs mold: 10 vs 11 program
headers (3 vs 4 PT_LOAD), 33 vs 39 sections — xld omits the empty `.dynsym`, `.dynstr`,
`.hash`, `.gnu.hash`, `.got.plt` and the donor's `.relro_padding`; xld's `.dynamic` `sh_link`
is 0 (readelf warns `Link field (0) should index a string section`; harmless to the loader —
follow-up for static-PIE structural parity); `.symtab` 54,778 vs 60,924 entries; `.strtab`
7.46 vs 8.40 MB.

Timing (2 alternating rounds through `run_argv.sh`, load1 7.4-12.7; includes the 8.2 s
argv loop, see the harness note above):

| linker | wall s | user s | system s | max RSS KB |
|---|---|---|---|---|
| mold 3.1.0 | 8.59 / 10.64 (median 9.62) | 7.65 / 8.09 | 0.34 / 0.41 | 10,240 / 5,944 |
| xld hybrid (`44168a9`) | 165.76 / 180.49 (median 173.13) | 163.95 / 164.52 | 0.80 / 1.07 | 1,120,380 / 1,118,832 |

Direct exec (no argv loop): mold 0.23/0.49 s wall (10,784/10,744 KB RSS); xld hybrid
(`aa722c9`+`10ad892`) 14.08/15.08 s wall, 13.68/14.63 s user, 1,095,476/1,094,816 KB RSS,
pre-`enter` 0.29/0.36 s, ICF 3.99/4.08 s of 14.02/15.03 s phase total; outputs identical
(`5d60fa2d…`, `790dcb81…`). ICF was 89.5% / 88.3% of the pre-fix hybrid CPU (147.4 s /
146.1 s of 164.7 / 165.5 s); output of the fixed binary is the same on every run.
(No interpreted round for crabc: each round would be ~8-9 min.)

#### Old snapshot context

On the earlier bundle snapshot (`0a7fcdc96`) the musl link first refused on the
`.rodata.cst4` merge defect fixed in `4f9759c` (see the roadmap section); after that fix
xld linked the musl product there (41,910,232 B, `959f82e9…`; mold flat 42,953,128 /
`0d986d0c…`); medians mold 10.17 s, xld hybrid 177.56 s, interpreted 9m59 s.

### Workload 1: aarch64 (xsh product, aarch64 Linux musl)

Run on sentry with native linux/arm64 containers (`DOCKER_CONTEXT=ctrs`, one container at a
time), 2026-12-29 after the 18:55Z lift: the `aarch64-unknown-linux-musl` bundles (XSH
master `7b8199fdc7`), oracle mold 3.1.0 flat relink, xld main `c29a4b6` interpreted (pinned
XSH interpreter in `xld-lab:a8529767156a9a89`) and the aarch64 hybrid native-program built
from the same sources (native-lex at `7b8199fdc7`: 1,352 of 1,459 functions, 33 sites in 24
functions, 104,960,184 B). All runs exit 0 on the exact flat argv with no adaptation. Full
detail: `.work/tmp/fleet-link/w1-aarch64/summary.md` (scratch `$W`).

| variant | linker | bytes | SHA-256 | wall s | user s | sys s | max RSS KB |
|---|---|---|---|---|---|---|---|
| musl | mold 3.1.0 (oracle) | 37,065,192 | `1a38089c…d541a4` (= `oracle.txt`) | 21.51 (median of 49.09 / 21.51 / 19.94) | 10.99 | 6.33 | 10,844 |
| musl | xld interpreted | 36,531,184 | `1c71cd28…b5f61ae` | 312.78 (1 round) | 292.07 | 2.29 | 1,026,120 |
| musl | xld hybrid | 36,531,184 | `1c71cd28…` identical | 77.49 | 71.46 | 2.81 | 1,104,676 |
| crabc | mold 3.1.0 (oracle) | 37,973,088 | `6e94d1cd…a68459` (= `oracle.txt`) | 15.82 (1 round) | 7.85 | 4.77 | 10,812 |
| crabc | xld interpreted | 37,511,920 | `403acc81…3218cee0` | 217.90 (1 round) | 214.11 | 1.58 | 1,129,876 |
| crabc | xld hybrid | 37,511,920 | `403acc81…` identical | 77.27 | 73.61 | 1.54 | 1,143,244 |

xld outputs are smaller (musl -534,008 B = -1.44%; crabc -461,168 B = -1.215%). Every
number in the table above was measured through `run_argv.sh` and includes its argv loop
(~9.6 s for 3,471 args; see the harness note in the x86_64 section). Direct exec (python
`os.execv`, `--cpus 1`, load1 ~10): mold 1.06/1.89 s wall musl (`1a38089c…`), 1.29/1.27 s
crabc (`6e94d1cd…`) — these mold rows and the 10.8 MB RSS in the table are the fork parent
(see the mold fork-mode correction in the x86_64 section: `--no-fork` is 1.54/0.82 s musl
and 1.61/0.80 s crabc, 207–223 MB RSS); xld hybrid at main
`aa722c9`+`10ad892` (binary 105,140,704 B, 1,352 of 1,460 functions) musl 15.29/11.33 s
wall, 12.25/10.34 s user, 0.68/0.24 s sys, 1,127,460/1,107,048 KB RSS, pre-`enter`
0.33/0.25 s, ICF 2.48/2.27 s of 12.90/10.56 s phase total (`1c71cd28…` identical); crabc
11.57/11.34 s wall, 10.14/10.39 s user, 0.36/0.29 s sys, 1,136,900/1,141,032 KB RSS,
pre-`enter` 0.21/0.24 s, ICF 2.21/2.27 s of 10.48/10.65 s total (`403acc81…` identical).
With the loop removed the hybrid is ~20-27x faster than interpreted on musl and ~18x on
crabc. Sentry host load was high during the musl rounds (load1 49-74 for mold's rounds,
recorded per round); the interpreted xld numbers are single rounds.

Phase CPU (XLD_TIMING, ticks/100): musl interpreted 294.33 s total with **ICF 149.11 s
(50.7%)**, relocate 41.81, emit 21.89, layout 17.64, preparation 14.81, select 13.92, gc
12.03; musl hybrid 74.24 s total with **ICF 52.06 s (70.1%)**; crabc interpreted 215.65 s
with **ICF 114.95 s (53.3%)**, relocate 25.94, select 13.17, layout 12.46, preparation
12.19; crabc hybrid 75.13 s with **ICF 54.75 s (72.9%)**. The hybrid timing here was taken
at xld `c29a4b6`, before the ICF optimization (`aa722c9`), which applies to both
architectures: aarch64 musl ICF 52.06 s -> 2.27-2.48 s and whole hybrid phase total 74.24 s
(11.82 s of it the shell loop plus XSH start) -> 10.56-12.90 s; crabc ICF 54.75 s ->
2.21-2.27 s and phase total 75.13 s -> 10.48-10.65 s (direct-exec numbers above).

Compatibility: `verify.xsh` exit 0 on mold's and xld's outputs for both variants; smoke
identical on all four checks (`xsh --version` → `xsh 0.0.1 (7b8199fdc…)`, `xshi` echo ok,
`print (1 + 2)` → 3, `xsh --no-config` refused exit 2 the same way). With `008a95a`
`compare.xsh` accepts static PIE and compares both kinds: musl (ET_EXEC) exits 1 with only
the expected deltas (xld's static Exec has no PT_GNU_RELRO and no `.relro_padding`; segment
signatures otherwise equal); crabc (static PIE) now compares and exits 1 with only xld's
omitted empty tables (`.hash`, `.gnu.hash`, `.dynsym`, `.dynstr`) and `.relro_padding`.
readelf deltas
(mold → xld): musl entry `0x3ec810` → `0x3edf60`, program headers 10 → 8 (4 → 3 PT_LOAD),
sections 30 → 28 (no `.got.plt`, `.relro_padding`), `.symtab` 125,330 → 124,497 entries,
`.strtab` 7.88 → 7.36 MB, TLS identical, no readelf warnings; crabc entry `0x27f928` →
`0x281788`, headers 11 → 10 (both keep GNU_RELRO/TLS, GNU_RELRO 0x43250/0x51c98 vs
0x43148/0x43798), sections 37 → 31 (no `.hash`, `.gnu.hash`, `.dynsym`, `.dynstr`,
`.got.plt`, `.relro_padding`), `.symtab` 126,623 → 126,297, `.dynamic` `sh_link=0` (readelf
warns `Link field (0) should index a string section`; harmless, same follow-up as x86_64).

### Memory: peak RSS of the complete XSH runtime link (`394cd78`)

Owner steering of 2026-12-29 evening: memory efficiency and scaling precede further speed or
parallelism work. Baseline at `895fadb` (x86_64, direct exec of the hybrid native-program,
main `10ad892` binaries), VmRSS after each `XLD_TIMING` phase mark (KB):

| phase | musl | delta | crabc | delta |
|---|---|---|---|---|
| enter (XSH runtime + argv + xld module) | 73,968 | 74 MB | 73,368 | 73 MB |
| load (3,446 objects, 105.7 MB) | 183,204 | +109 | 185,480 | +109 |
| **select** (`select_with_roots`, `version_names.normalize`) | 504,120 | **+320** | 511,436 | **+318** |
| prepass (comdat, provides, strip) | 513,640 | +10 | 519,972 | +9 |
| gc | 611,444 | +98 | 620,104 | +88 |
| icf | 754,232 | +143 | 711,504 | +91 |
| merge | 769,000 | +15 | 728,396 | +17 |
| resolve | 873,788 | +104 | 882,344 | +150 |
| dynamic | 923,324 | +50 | 872,260 | −10 |
| layout | 946,556 | +23 | 897,328 | +24 |
| relocate | 1,004,640 | +58 | 926,424 | +29 |
| pack | 1,021,232 | +17 | 943,380 | +17 |
| **emit** (image build/serialize) | 1,179,180 | **+158** | 1,098,232 | **+155** |
| stamp (build id) | 1,173,616 | (HWM 1,177,664) | 1,098,296 | (HWM 1,095,476) |
| publish (after write) | 883,564 | freed | 804,648 | freed |

Attribution at peak (temporary `XLD_MEMDUMP` instrument build, removed):
3,886 selected objects (3,446 explicit + 440 archive members), 211,627 sections (live 207,741
after select, 156,617 after gc, 153,799 after icf, 148,403 after merge), 245,118 symbols,
71,515 relocation tables / 668,687 relocations (41,325 / 533,183 after merge), 25.28M section
name chars, 24.66M symbol name chars; 3,448 `sources`/`capture` entries; layout 64,707 pieces
(37.47 MB), relocate 64,467 pieces (32.91 MB), pack 98,347 runs (33.18 MB), image 41.88 MB,
object sites 78,345, resolved sites 78,368, versioning exported 78,345, import_index
`first_references` 30,129. XSH native sizes: `LoweredValue` 32 B, `RecordVec` 40+40×fields
(Section 400 B, RelocationColumns 400 B, Site 120 B, Symbol 440 B, Run 120 B, Piece 160 B,
emit Entry 320 B), SharedList element 32 B, Map node ~80 B, Str 16 B + bytes.
Peak composition (emit/stamp, 1,188 MB): runtime+xld module ~70; input file bytes held by
sources/views 108; parsed object graph retained ~180 (Section records ~59, section names ~30,
symbol columns/names ~50, relocation records/columns ~33, lists); resolution/site maps: object
sites 14 + resolved sites 14 (both kept to the end) + import_index 17 (built even with zero
libraries) + exported map 8; layout ~15; relocated bytes 33; packed runs 12; emit transient
+158 (Entry 17, strtab names/parts/offsets ~20, tables/trailer 9, 42 MB image duplication in
the parts concat and trailer copy); stamp +108 (42 MB digest copy while the old image was
alive, relocation tables still alive); the rest is allocator-resident freed pages.

Fixes (`6320292`, `1c835a4`, `394cd78` on main): parse gives each non-table section its own
bytes (`bytes.with_bytes(...)` one copy instead of a view over the whole input file) and
leaves table-section bytes empty, so input files are released after selection; `load` captures
input bytes only for `--repro`; `versioning.apply` takes a plain-export path for static and
static PIE; link clears selection, GC/ICF resolution maps, removed/groups lists when not
printed, intermediate merge parts and post-relocate relocations; `serialize` fills a zeroed
image in place and `stamp_placement` writes the build id in place instead of copying the
image; discarded sections share one `discarded_section()` record.

Results (threadripper, direct exec hybrid, 2 rounds each):

| workload | input bytes | peak RSS before | peak RSS after | delta |
|---|---|---|---|---|
| musl (3,446 objects) | 108,262,044 | 1,186,904 / 1,168,732 KB | 1,024,068 / 1,022,816 KB | −154,376 KB (−13.1 %) |
| crabc (3,388 objects) | 110,746,326 | 1,133,100 / 1,088,920 KB | 976,096 / 975,612 KB | −135,156 KB (−12.2 %) |
| fixture (1,217 objects) | 47,831,320 | 291,888 / 292,232 KB | 282,888 / 285,688 KB | −7,772 KB (−2.7 %) |
| synthetic 27.25 MB | 27,248,720 | 279,136 KB | 242,512 KB | −13.1 % |
| synthetic 54.50 MB | 54,497,440 | 408,584 KB | 378,368 KB | −7.4 % |
| synthetic 108.99 MB | 108,994,880 | 661,116 KB | 648,384 KB | −2.0 % |
| synthetic 211.45 MB | 211,451,296 | 1,772,572 KB | 1,658,460 KB | −6.4 % |

RSS per input byte: musl 11.14 → 9.68, crabc 10.27 → 9.02, fixture 6.25 → 6.09 (the
synthetics duplicate object subsets with `--allow-multiple-definition`, single rounds at
`6320292`). Phase RSS after the change (musl): emit 1,026,440 KB, stamp 937,556 KB, HWM
1,024,068 KB; every phase from icf onward is 60–250 MB lower; the early phases are ~50 MB
higher because the 42 MB owned section bytes overlap the still-live input files before the
sources are released. Wall time unchanged (musl 20.11/16.41 s before vs 19.47/17.43 s after;
crabc 14.46/13.55 vs 13.55/12.84; load1 4–9).

Guards: outputs byte-identical on every run (musl `3818e016…`, crabc `790dcb81…`, fixture
`e710c9c1…`); `make check` 965 passed, purity clean; x86_64 matrix 433/433 dynamic,
36/36 + 36/36 ladder, 54/54 static, ratchet no loss; fixture perf ratchet no regression
(execution allocation bytes 7.17 → 6.79 GB, −5.3 %; count 33.84 → 31.52 M, −6.9 %; peak
225.0 → 213.3 MB).

**aarch64 memory re-time (2026-12-30 00:45-00:49Z, sentry arm64 containers `--cpus 1`, direct exec).**
Hybrid rebuilt at main `6053696` (XSH `05cec99bc` native-lex; `compiled: 1355 of 1463`, no
interpreted `unresolved.references`), 105,283,576 B. RSS (load-independent): musl **922,324 /
933,196 KB** (baseline `10ad892` 1,127,460 / 1,107,048 KB → **−17 %**); crabc **992,304 /
989,976 KB** (baseline 1,136,900 / 1,141,032 KB → **−13–14 %**). Baseline optimum was 1.13/1.14
GB; now ~0.92–0.99 GB. Outputs byte-identical (`1c71cd28…`, `403acc81…`). Phase tables at
`6053696` were taken at host load1 30–50 (Transfusion resumed after the lift), so wall/CPU are
not comparable: musl r2 phase total 17.23 s with layout **1.48 s** (was 2.37–2.95 at `10ad892`),
icf 5.50 (load-inflated; quiet baseline 2.27–2.48), gc 2.86, resolve 1.32, relocate 1.27,
select 1.03, load 0.85, dynamic 0.60, merge 0.75; crabc r2 12.99 s total with layout **1.50 s**
(was 2.53–2.56), icf 3.41, gc 1.84, resolve 0.83, relocate 1.45, dynamic 0.68. An earlier
`394cd78` build at load 5–11 measured wall 12.29 s (musl r1; layout 3.02, still with the
interpreted `references`) and 13.58–17.65 s crabc. So the memory round also halves aarch64
`layout` (2.4–3.0 → 1.5 s); `icf` (~2.5–3.4 s) and `layout` remain the largest aarch64 timed
phases.

Remaining headroom (not done): `resolution.objects` and `layout` stay live through emit;
emit still builds `Entry` lists per symbol; relocation tables (33 MB) stay live through
serialize because clearing them earlier raised RSS (allocator residency); selection maps
are the largest early peak; a compact owned section-data representation would be a contract
change. XSH-side notes for the runtime lane: interpreter block-scoped slots live until
function return, `bytes.zero`/`bytes.concat` double-peak (Vec then Arc), zero-length
`bytes.slice` returns a view pinning the backing Arc, and the allocator retains freed pages
(mimalloc purge).

**At the `72cf45b24` pin (threadripper, hybrid native-program from the 3a+3b native-lex, w1
musl, direct exec, load 3.7–10).** Phase RSS (KB, one hybrid run with `XLD_TIMING`): enter
75,528 (HWM 143,204) → load 183,156 → **select 531,552** (HWM 536,412) → prepass 441,288 →
gc 524,172 → icf 528,732 → merge 523,340 → resolve 568,960 (HWM 586,284) → dynamic 606,992
(HWM 637,912) → layout 577,300 → relocate 617,536 → pack 630,696 → **emit 772,756–780,820
(peak)** → stamp 677,476 → publish 657,332. Peak RSS 769,760–779,400 KB over 8 runs (mean
775,000 KB) vs mold `--no-fork` ~220 MB. The interpreted `conformance/perf.tsv` row
(519,472 KiB) is the interpreter's module-preparation high-water at `enter` (HWM 520,048
KB; `VmRSS` 111,724 KB by `load`; the interpreted link's own working set is 111–199 MB),
not the link's RSS. A temporary `serialize_probe` build with marks inside `serialize` split
the emit rise (631 → 775 MB) into `symbols.build` +59 MB, `sections.tail` +2 MB,
`bytes.zero(41.88 MB)` +75 MB (Vec→Arc double allocation), fill loop +0 — allocator-
resident pages, not a leak.

Round `a731256` (relocated pieces die in `relocate_and_pack`'s frame; object relocation
tables cleared before serialize unless `--z-rewrite-endbr`): peak **766,444 KB mean over 4
runs (765,368–767,536) vs 775,000 KB over 8 (769,760–779,400) — −8.6 MB (−1.1 %)**, output
`a86434b6262c1ba2…` identical, phases unchanged. Measured and rejected: writing the symbol
table in place (`bytes.zero(24×(n+1))` + `bytes.with_le` per field; +11 MB with function-
scope `packed`, −11 MB with block-scope) and block-scope `packed` so it dies before `stamp`
(+11 MB with the old encoder) — per-binary spreads are tight but the sign flips with
unrelated changes, allocator page placement rather than a saving. Remaining headroom is
runtime-side: `bytes.zero`/`bytes.concat` Vec→Arc double-peak (42 MB image), interpreted
`build_report` frames (that proc is refused for an `ExprModuleCall`), and the allocator's
page retention.

### Workload 2: Crabc-linked static PIE binaries (x86_64 and aarch64)

Products: Crabc's pinned `compat/lua` static-PIE pair (`lua`, `luac`), the static half of its
`lua-static-source-build` gate; a small Rust std consumer (`rustcrabc`: sorted `Vec`, a spawned
thread returning `6*7`, `println!`) through xld's Rust Crabc closure; and (x86_64) the `xsht`
CLI from the xsh workspace compiled against the same Crabc sysroot. Lua 5.4.8 (`4f18ddae…`) is
built with the gate's roster and flags (`compat/lua/run.py` at release `d783a643`): 20 core + 12
lib sources, the three linked static preload fixtures (`crabc_probe.c`, `crabc_fail.c`,
`static_preload.c`) and the patched `linit.c` registration, plus the main (`lua.c` / `luac.c`)
object = 37 objects compiled through Crabc's sealed static driver `crabc-cc` (`-static-pie`, gcc
15.2.0; `-std=gnu99 -O2 -fno-builtin -fno-stack-protector -DLUA_USE_POSIX -DLUA_COMPAT_5_3`, the
driver adding `-nostdinc -isystem <sysroot>/usr/include [-isystem <sysroot>/usr/include/crabc-linux-uapi]
-fstack-protector-strong -fPIE -c`). `rustcrabc` uses rustc 1.102.0-nightly (5b7b37aef
2026-11-08), `cargo build --profile verification -Z build-std=std
-Z build-std-features=optimize_for_size --target <triple>` with the Crabc recipe rustflags
(`-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=…
-Cforce-unwind-tables=no -C target-feature=+crt-static -C link-arg=--defsym=__isoc23_sscanf=sscanf
-C link-arg=--defsym=__isoc23_strtol=strtol -C link-arg=--build-id=sha1 -C link-arg=--icf=safe
--cfg=rustix_use_libc -C link-self-contained=no`; x86_64 `-C target-cpu=x86-64-v3`, aarch64
`-C target-cpu=generic -C target-feature=+aes,+sha2 -C link-arg=-static-pie`) through xld's
`dev/crabc-linker.sh` adapter with its `mold` call replaced by a logging capture wrapper.
`xsht` (xsh main `0a7fcdc96`, verification profile, build-std, `xsht/native-tests` +
`xsht/allocator-bun`) is the same recipe applied to the xsh workspace's `xsht` binary.

Provider: the pinned Crabc release static sysroot
`release-d783a6435c41f0878d7556039c93f2fdb12867ba` (archives `2e611be9…` x86_64 and `aef7b689…`
aarch64); its five runtime inputs hash-identically to xsh's `provider-inputs.txt`, plus the
unwind archive:

| provider input | x86_64 SHA-256 | aarch64 SHA-256 |
|---|---|---|
| `sysroot/usr/lib/rcrt1.o` | `c8732e143fd4066b…` | `349cc8645cd8627c…` |
| `sysroot/usr/lib/crti.o` | `9bda34fda969c0b4…` | `b0049b4911f5f9ac…` |
| `sysroot/usr/lib/libc.a` | `f30ce1d43b1eece2…` | `db28fc23ab5c095e…` |
| `sysroot/usr/lib/libcrabc-builtins.a` | `214bc43231e77a83…` | `aaa735b2bcafeb06…` |
| `sysroot/usr/lib/crtn.o` | `9dea13a20c3124ac…` | `bb623e31762f8400…` |
| `unwind/libcrabc-unwind.a` | `48c22269a07b2044…` | `ab097cacf5c8a1f6…` |

Crabc's sealed static C driver does not link `libcrabc-unwind.a` (its static-PIE plan is exactly
`rcrt1.o crti.o <objects> libc.a libcrabc-builtins.a crtn.o`); the two Rust products close over
`libcrabc-unwind.a` as well.

Argv capture: for Lua the real driver link ran once with `/usr/bin/mold` replaced by a logging
wrapper (the driver hardcodes that path; the host has mold 2.39.1 there, so capture ran in a
container with the wrapper logging argv and execing mold 3.1.0). The captured 55-line argv equals
`crabc-cc --print-link-plan -static-pie`:

```
-static -pie --no-dynamic-linker --no-undefined --eh-frame-hdr --gc-sections
-z relro -z now -e _start
<sysroot>/usr/lib/rcrt1.o <sysroot>/usr/lib/crti.o <36 objects in roster order>
<sysroot>/usr/lib/libc.a <sysroot>/usr/lib/libcrabc-builtins.a
<sysroot>/usr/lib/crtn.o -o <out>
```

No adaptation, no refusal, empty stderr for both linkers. Inputs `lua`: 41 files = 36 application
objects (536,328 B) + 3 CRT objects (8,312 B) + 2 archives (4,772,146 B) = 5,316,786 B; `luac`:
549,688 B application objects, 5,330,146 B total. `rustcrabc` adapter argv after dropping the
adapter's diagnostic `--trace` (identically for both linkers): 35 files = 18 captured objects + 3
CRT (48,888 B) + 11 rlibs (2,251,196 B) + 3 archives (4,900,150 B) = 7,200,234 B; the standard
x86_64/aarch64 Rust parent argv passes `-lunwind` and `-lc` through the adapter, which appends
`unwind/libcrabc-unwind.a`, `libc.a` and `libcrabc-builtins.a`. Oracle: mold 3.1.0 `54645248…`
(workload 1's oracle); candidate: xld main `7e1b03d` hybrid native-program built through the lane
pipeline (`native-lex-master` package `--hybrid`: 1,354 of 1,463 functions, 33 sites in 24
functions; XSH `05cec99bc`; 110,995,312 B, SHA `b72997cd627bd5fe…`), plus the interpreted XSH
(`/opt/xsh/xsh` in `xld-lab:a8529767156a9a89`, XSH `0.0.1 (866a71b5…)`, `/xld` = main `7e1b03d`)
for one round.

**Mold fork note.** mold 3.1.0 forks a worker by default (`--fork`, from `mold --help`): wait4
and `/usr/bin/time -v` then report only the ~5–6 MB parent (0.00 s user, 0.01 s sys) and miss the
worker's CPU and RSS. All mold rows here add `--no-fork` (a process-model flag only: identical
inputs, order and output bytes; wall is the same). Earlier receipts' 4–11 MiB mold RSS figures
are the default fork parent. The accurate mold figures still sit well below xld's RSS, but by
4–6x rather than 100x.

#### x86_64

Lua (`lua` and `luac`; 2 alternating rounds, python `os.fork` + direct `os.execve` with
`os.wait4` rusage, host load1 9.14–9.37; interpreted rows from one `/usr/bin/time -v` round at
load1 5.5):

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `lua` | mold 3.1.0 | 0 | 738,984 | `c9bb11b724d4e51d311c7835be44d8a012a67fd9173d5dc21c2619a4cf1b9902` |
| `lua` | xld hybrid | 0 | 734,560 | `81079bc57caf369c4a042eca6cf790cd7d57d46941ae77d6ac736bc7c4ab7c3a` |
| `lua` | xld interpreted (1 round) | 0 | 734,560 | `81079bc5…` identical |
| `luac` | mold 3.1.0 | 0 | 554,112 | `928aa5a95c648ff3637391321ac519e4c91633d9de7d918265bd180025a5194b` |
| `luac` | xld hybrid | 0 | 551,752 | `fbf9f60fbb381c157e59f4d004272df9988a3ccb0467d521a5ae7ce00677de98` |
| `luac` | xld interpreted (1 round) | 0 | 551,752 | `fbf9f60f…` identical |

| product | linker | round | wall s | user s | sys s | max RSS KB |
|---|---|---|---|---|---|---|
| `lua` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.12 / 0.11 | 0.09 / 0.09 | 1.14 / 1.12 | 24,024 / 24,008 |
| `lua` | xld hybrid | 1 / 2 | 0.57 / 0.58 | 0.51 / 0.53 | 0.04 / 0.03 | 145,548 / 146,796 |
| `lua` | xld interpreted | 1 | 4.55 | 4.36 | 0.14 | 553,168 |
| `luac` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.09 / 0.10 | 0.10 / 0.08 | 0.88 / 1.26 | 24,012 / 22,004 |
| `luac` | xld hybrid | 1 / 2 | 0.53 / 0.55 | 0.49 / 0.49 | 0.03 / 0.04 | 146,112 / 144,916 |
| `luac` | xld interpreted | 1 | 4.07 | 3.89 | 0.14 | 551,448 |

xld is 4,424 B smaller on `lua` (-0.60 %) and 2,360 B smaller on `luac` (-0.43 %). Hybrid vs
mold: ~5x wall, ~5.5x user CPU and ~6x RSS (mold's larger sys CPU is its multi-threaded worker;
its wall is shorter because it uses all cores, xld is single-threaded); hybrid vs interpreted:
~8x wall and ~8x user CPU, 3.8x lower RSS. Hybrid phase CPU (`XLD_TIMING`, 10 ms ticks; `lua`
r1): `enter` 19 (startup before the link), load 1, select 2, prepass 0, gc 2, icf 0, merge 2,
resolve 1, dynamic 2, resolve2 0, layout 5, relocate 2, pack 0, emit 0, stamp 1, publish 0 = 37
ticks (0.37 s; `/usr/bin/time` 0.38 s at load 2.6). The link is startup-dominated at 37 objects.
Peak RSS is not input-proportional: the same hybrid binaries settle to 74–76 MB VmRSS at `enter`
(HWM 143 MB) on workload 1's 3,480-arg argv where the allocator purges, but retain the 144 MB
startup high-water on this 55-arg link (`enter` VmRSS 144,204 KB, HWM 147,296 KB). Scaling is not
admitted for `lua` (37 application objects / 0.5 MB); the roadmap's synthetic sweeps remain.

Rust consumer (`rustcrabc`; 2 alternating rounds, wait4 harness, load1 9.37; interpreted one
round inside `xld-lab` at load1 10.77):

| linker | exit | bytes | SHA-256 | wall s (r1/r2) | user s | sys s | max RSS KB |
|---|---|---|---|---|---|---|---|
| mold 3.1.0 `--no-fork` | 0 | 368,176 | `253c417c01003c3c24d930fa8b074c00560bb4b937885b437eb684fcdf0bd230` | 0.09 / 0.09 | 0.14 / 0.10 | 0.70 / 1.06 | 25,640 / 25,628 |
| xld hybrid | 0 | 357,024 | `acaaa1cf9b33952c771d20991d4295b71360820f70be142e00fa4661326c942c` | 0.67 / 0.64 | 0.61 / 0.60 | 0.04 / 0.04 | 146,120 / 147,148 |
| xld interpreted | 0 | 357,024 | `acaaa1cf…` identical | 6.23 | 5.38 | 0.24 | 552,392 |

xld is 11,152 B smaller (-3.03 %); hybrid vs interpreted 9.8x wall, 9.5x user CPU; hybrid vs
mold ~7x wall, ~5x user CPU, ~5.7x RSS. Hybrid phase CPU (`r1`, 58 ticks = 0.58 s): `enter` 25,
load 0, select 6, prepass 1, gc 4, icf 7, merge 3, resolve 3, dynamic 2, layout 4, relocate 1,
emit 1, stamp 1, publish 0.

`xsht` linked against the pinned Crabc sysroot (x86_64; same source snapshot, profile and
features as the stock-musl build below, with the Crabc recipe rustflags plus the
`dev/crabc-linker.sh` adapter whose `mold` call logs argv and whose diagnostic `--trace` is
dropped identically for both linkers): 251-line argv; 221 direct inputs = 19 objects (47,424 B:
16 captured rustc CGU/symbol objects + `rcrt1.o`/`crti.o`/`crtn.o`) + 199 rlibs (130,823,772 B) +
3 archives (4,900,150 B: `libcrabc-unwind.a`, `libc.a`, `libcrabc-builtins.a`) = 135,771,346 B.
mold 3.1.0 produces 48,742,016 B `4aa0e7fd8373124e5e42255a0dc63943002724b408b4469b8c28d0f0b4a95238`
(the cargo build product); xld hybrid produces 47,584,088 B
`d9b4ac0865e0f29ba19cd362b5cf841d83867ee432a2508859c1f21b2bff98a1` (-1,157,928 B, -2.37 %), and
it runs `xsht 0.0.1`. Timing (2 alternating rounds, wait4 harness, load1 23.35–27.51): mold
`--no-fork` 0.62/0.62 s wall, 0.79/0.77 s user, 7.75/8.73 s sys, 243,244/244,752 KB RSS
(23.35/27.51); xld hybrid 22.02/21.04 s wall, 21.46/19.89 s user, 0.50/0.48 s sys,
1,019,100/1,018,472 KB RSS (23.35→27.78 / 27.78→27.51). verify.xsh exit 0 on both; compare.xsh exits
1 with the same seven lines as `rustcrabc` (undefined strong `__tls_get_addr` in reference and
candidate — the linker relaxed the TLS sequence, no relocation or disassembly reference remains —
plus omitted `.hash`, `.gnu.hash`, `.dynsym`, `.dynstr`, `.relro_padding`); readelf deltas: program
headers 11 → 10, sections 39 → 33, entry `0x3adbb0` → `0x3af9b0`, `.text` 0x1fef498 → 0x1fef398
(-256 B), `.rela.dyn` 0xac488 unchanged (29,403 relative relocations), `.got` 0xc658 → 0xc650,
`.symtab` 65,687 → 59,218, `.strtab` 9,351,452 → 8,342,308 B, `.dynamic` 0x1a0 → 0x130 with
`DT_FLAGS` losing `STATIC_TLS` and `sh_link=0` (the known readelf warning), `.rodata` 0x29a860,
`.data` 0x8e30 and `.bss` 0x424c00 unchanged. `xsht --version` and `--help` are identical.

Compatibility (x86_64): `verify.xsh` exit 0 on all eight outputs. `compare.xsh` on `lua`/`luac`
exits 1 with only the expected static-PIE deltas (candidate omits mold's empty `.hash`,
`.gnu.hash`, `.dynsym`, `.dynstr` and `.relro_padding`); relocation tables identical (1,037
`R_X86_64_RELATIVE` for `lua`, 662 for `luac`, all relative). On `rustcrabc` `compare.xsh` exits 1
with the same five section deltas plus `reference: undefined strong symbol __tls_get_addr` and
`candidate: undefined strong symbol __tls_get_addr`: both linkers relaxed the TLS local-dynamic
sequence (0 relocations reference it, absent from the disassembly, the thread smoke prints
`answer=42`), leaving only the symbol-table entry from the std/rustix input object. readelf
deltas (mold → xld): `lua` program headers 10 → 9 (4 → 3 PT_LOAD: xld keeps the RELRO page and
the `.data` page in one RW LOAD; TLS 0x18/0x30 and GNU_RELRO present in both, GNU_RELRO
0x4148/0x42d0 → 0x40b8/0x4350); sections 40 → 34 (omitted empty tables, `.got.plt`,
`.relro_padding`); entry `0x25430` → `0x253b0`; `.text` 0x6592a, `.rodata` 0x8220, `.data`
0x1730, `.bss` 0xe6c0, `.rela.dyn` 0x6138 unchanged; `.dynamic` 19 → 12 entries (mold's
PLTGOT/SYMTAB/SYMENT/STRTAB/STRSZ/HASH/GNU_HASH entries disappear with the omitted tables; xld's
`DT_FLAGS` is `BIND_NOW`, matching lld, while mold adds `STATIC_TLS`; both `FLAGS_1 NOW PIE`);
`.symtab` 2,292 → 2,198 entries (0xd6e0 → 0xce10 B), `.strtab` 64,483 → 62,368 B, `.shstrtab`
0x191 → 0x159; `.rodata.cst8` +8, `.rodata.str1.1` +19, `.rodata.str1.8` +8, `.got` -8. `luac`:
entry `0x18df0` → `0x18db0`, `.symtab` 1,767 → 1,691, `.strtab` 49,522 → 47,509 B. `rustcrabc`:
program headers 11 → 10 (TLS 0x58/0x80 identical; GNU_RELRO 0x2e48/0x30f0 → 0x2db8/0x3130),
sections 35 → 29, entry `0xcfb0` → `0xcf70`, `.text` 0x2df8a, `.rodata` 0xbe0, `.data` 0x16b0,
`.bss` 0xe640, `.rela.dyn` 0x3120 (524 relocations) unchanged, `.symtab` 1,621 → 1,456,
`.strtab` 71,500 → 64,114 B, `.got` 0x490 → 0x488. xld emits one readelf warning per output,
the known static-PIE `.dynamic` `sh_link=0` (`Link field (0) should index a string section`;
harmless, same follow-up as workload 1). For reference, `ld.lld` on the identical `lua` argv
exits 0 with 732,112 B, 32 sections and `DT_FLAGS BIND_NOW` only: xld's table omissions and
missing `STATIC_TLS` match lld rather than mold.

Behavior: identical stdout/stderr/exit on mold and xld builds for `lua -v` (`Lua 5.4.8 Copyright
(C) 1994-2025 Lua.org, PUC-Rio`), `-e 'print(1+2); io.write("ok\n")'` (`3`/`ok`), `luac -v`,
`luac` bytecode generation (files byte-identical, 5,496 B), and the full static-lane
`exercise.lua` workload from source and bytecode (`LUA_FIXTURE_OK alloc=32651 buffer=10 file=11
require=cached child=ok utf8=2`, stderr `LUA_FIXTURE_STDERR`, exit 0; covers the linked
`crabc_probe`/`crabc_fail` preload modules, allocation/buffer/openat round trips, controlled
init-failure path, string/table/utf8/math, stdio buffered rename, env/time/date and `io.popen`).
`rustcrabc` prints `rustcrabc argv=1 sort=[1, 2, 3] answer=42` on both. No refusals or
diagnostics on either route.

#### aarch64

Run on sentry with native linux/arm64 containers (`DOCKER_CONTEXT=ctrs`, one at a time) after the
23:15Z quiet window. The pinned aarch64 Crabc release static sysroot was extracted into a
case-sensitive Docker volume (`w2-crabc-aarch64`); its provider-input hashes match the table
above. The 37-object `compat/lua` roster was compiled with the container's clang-23 23.1.5
(`-nostdinc -isystem /crabc/sysroot/usr/include -fstack-protector-strong` plus the gate flags;
`gcc` is absent in the arm64 `xsh-test` image) and linked once through the sealed `crabc-cc`
driver with a logging `/usr/bin/mold` wrapper to capture the 57-line argv (`-static -pie
--no-dynamic-linker --no-undefined --eh-frame-hdr --gc-sections -z relro -z now -e _start
/crabc/sysroot/usr/lib/rcrt1.o /crabc/sysroot/usr/lib/crti.o <36 objects> --start-group
/crabc/sysroot/usr/lib/libc.a /crabc/sysroot/usr/lib/libcrabc-builtins.a --end-group
/crabc/sysroot/usr/lib/crtn.o -o <out>`). Both linkers took that exact argv inside
`xsh-test:3d56101fa395572f` with `--cpus 1 --memory 6g`; oracle mold 3.1.0
(`/opt/laputa/mold/bin/mold`, `54645248…`); candidate xld hybrid native-program built at main
`394cd78` (identical `src/` to `7e1b03d`, which changes docs only; 105,267,272 B, SHA
`c10e5b1a…`); one interpreted round via `xld-lab:a8529767156a9a89` (`/opt/xsh/xsh`). Host load1
was 0.16–0.42.

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `lua` | mold 3.1.0 | 0 | 789,712 | `2c8272288b61ddbae21c47c1521233e6298d80e2b0f07935606a8643062b9006` |
| `lua` | xld hybrid | 0 | 849,048 | `db8c0f4f887399d986c16bf78e9549d0bee4c8e1118a6bf8a6f7eada24df88ed` |
| `lua` | xld interpreted | 0 | 849,048 | `db8c0f4f…` identical |
| `luac` | mold 3.1.0 | 0 | 617,904 | `9b0431da7656bd907104475a2bdee10d6a7a5d644c7ce504e4086959d98a751f` |
| `luac` | xld hybrid | 0 | 622,728 | `eff9d5123d0f24dd942b6d455e5798ff5665bbb72a3ffa616f0b22d9a8897679` |
| `luac` | xld interpreted | 0 | 622,728 | `eff9d512…` identical |

Here xld is **larger** than mold: +59,336 B (+7.51 %) on `lua` and +4,824 B (+0.78 %) on `luac`.
The `lua` delta is file padding: mold emits two RW PT_LOADs (RELRO segment filesz 0x3cf8 ending
before `.data`; second LOAD `.data`/`.bss` filesz 0x1730), while xld emits one RW LOAD (offset
0x8d788, vaddr 0xad788, filesz 0x13fa8, memsz 0x227b8) with `.data` at page-aligned vaddr
0xc0000 / file offset 0xa0000, materializing the ~60 KB zero gap (0x91440→0xa0000) in the file.
xld also carries more symbols on aarch64 (`.symtab` 3,653 → 3,840 entries and 87,672 → 92,160 B;
`.strtab` 68,358 → 63,227 B), more relative relocations (`.rela.dyn` 22,224 → 22,368 B, 926 → 932
for `lua`; 14,088 → 14,256 B, 587 → 594 for `luac`), `.got` 280 → 320 (`lua`) and 152 → 200
(`luac`), `.text` 442,536 → 442,532 (-4 B), `.rodata.cst16` +160 and `.rodata.str1.1` +14 (`lua`).
Entries `0x31688` → `0x31728` (`lua`), `0x264e8` → `0x265a8` (`luac`); program headers 10 → 9
(4 → 3 LOAD), sections 38 → 32; `.dynamic` 19 → 12 with `DT_FLAGS` `BIND_NOW` only vs mold
`BIND_NOW STATIC_TLS`, and `sh_link=0` (the known readelf `Link field (0) should index a string
section` warning).

Later fix `da2fb60` (relro padding, after the `.dynstr` fix): the relro region is padded to the
page end with the donor's `.relro_padding` NOBITS section and the next chunk resumes a page past
the last relro chunk, so the gap is no longer written and the following writable section starts
its own RW LOAD. Re-linked with xld main `da2fb60` interpreted (`xld-lab:cb1dd505a5154b58`
`/opt/xsh/xsh`, the same argv): `lua` 788,952 B (`88e9e7c5…`, −60,096 vs the earlier xld,
−760 vs mold), `luac` 618,192 B (`56ce0452…`, −4,536 vs earlier, +288 vs mold), `rustcrabc`
428,728 B (`9db43c8f…`, −55,160 vs earlier, −1,352 vs mold); `verify.xsh` exit 0; `compare.xsh`
against mold exits 1 with only the three omitted tables (`.hash`, `.gnu.hash`, `.dynsym`) — the
earlier `.relro_padding` line is gone. `lua-gap` LOADs: R 0x21600, RX 0x6c1c4, RW 0x3cb8/0x12838
(relro incl. `.relro_padding` 0xeb80 at 0xb1480), RW 0x1730/0xff40.

Timing (2 alternating rounds, wait4 harness, `--cpus 1 --memory 6g`, host load1 0.16–0.23;
interpreted rows one round at load1 0.23–0.42):

| product | linker | round | wall s | user s | sys s | max RSS KB |
|---|---|---|---|---|---|---|
| `lua` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.02 / 0.02 | 0.01 / 0.01 | 0.01 / 0.00 | 22,652 / 29,032 |
| `lua` | xld hybrid | 1 / 2 | 0.58 / 0.47 | 0.39 / 0.38 | 0.10 / 0.06 | 140,576 / 140,816 |
| `lua` | xld interpreted | 1 | 5.64 | 4.94 | 0.44 | 534,424 |
| `luac` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.02 / 0.02 | 0.01 / 0.01 | 0.01 / 0.00 | 28,920 / 29,128 |
| `luac` | xld hybrid | 1 / 2 | 0.45 / 0.43 | 0.36 / 0.35 | 0.05 / 0.04 | 140,764 / 140,816 |
| `luac` | xld interpreted | 1 | 4.38 | 3.98 | 0.21 | 550,760 |

Hybrid vs interpreted: 10.7x wall / 12.8x user CPU on `lua` (3.8x lower RSS) and 9.7x / 11.4x on
`luac`; hybrid vs mold: ~26x wall and ~38x user CPU on `lua` (~22x / 36x on `luac`), ~5x RSS —
the tiny 5.3 MB input makes the 0.02 s mold link and the ~140 MB xld runtime baseline dominate.

Compatibility (aarch64): `verify.xsh` exit 0 on all four outputs; `compare.xsh` exits 1 on both
with exactly the same five expected static-PIE lines as x86_64 (missing `.hash`, `.gnu.hash`,
`.dynsym`, `.dynstr`, `.relro_padding`). Smoke identical on mold and xld for `lua -v`, `-e`
arithmetic, the full `exercise.lua` source and bytecode runs (`LUA_FIXTURE_OK alloc=32651
buffer=10 file=11 require=cached child=ok utf8=2`, stderr `LUA_FIXTURE_STDERR`), `luac -v`, and
byte-identical 5,496 B bytecode files. No refusals or diagnostics; no xld defects found (the
aarch64 size delta is the single-RW-LOAD zero padding and extra aarch64 symbols, not a malformed
output).

The Rust consumer on aarch64 (same crate and recipe with `-C target-cpu=generic
-C target-feature=+aes,+sha2 -C link-arg=-static-pie`): 61-line resolved argv (62 captured with
the adapter's `--trace` dropped); 32 direct inputs = 18 objects (42,912 B) + 11 rlibs
(2,371,606 B) + 3 archives (5,200,500 B) = 7,615,018 B. mold 3.1.0 produces 430,080 B
`8a978b014bc2aa14503c5857fe300598401bba036338fa3ca7452e2b4fb243bb` (= the cargo build
product); xld hybrid produces 483,888 B
`7fcefc0578ecb1fdd2d45b210b68d7974548da87a8045168ac56561c8caa35a8` (+53,808 B, +12.51 %) and the
interpreted xld produces the identical `7fcefc05…` bytes. Timing (2 rounds, load1 0.73): mold
`--no-fork` 0.02 / 0.02 s wall, 0.01 / 0.01 s user, 0.00 / 0.01 s sys, 32,472 / 32,472 KB RSS;
xld hybrid 0.60 / 0.58 s wall, 0.50 / 0.46 s user, 0.05 / 0.07 s sys, 140,704 / 140,896 KB RSS;
interpreted (1 round, load1 0.57→0.60) 5.08 s wall, 4.72 s user, 0.21 s sys, 549,364 KB RSS
(hybrid vs interpreted 8.6x wall, 9.7x user CPU). `verify.xsh` exit 0 on both; `compare.xsh`
exits 1 with only the five expected section lines (no `__tls_get_addr` line on aarch64). readelf
deltas: program headers 11 → 10, sections 34 → 28, entry `0x1bd08` → `0x1be28`, `.text` 0x33f00
→ 0x33efc (-4 B), `.rodata` 0x9e8 unchanged, `.rodata.cst16` 0x1a0 → 0x240 (+160), `.rela.dyn`
2,472 → 2,496 B (407 → 417 relative relocations), `.got` 208 → 280, `.symtab` 3,064 → 3,274
entries (73,536 → 78,576 B), `.strtab` 76,003 → 69,595 B, `.dynamic` 20 → 13 entries
(`sh_link=0`, `DT_FLAGS` `BIND_NOW` only), `.data` 0x16b0 and `.bss` 0xe7c1 unchanged; the
+53,808 B file delta is again the single RW LOAD's ~55 KB page-gap padding (`.data` at file
offset 0x50000 vs mold 0x426c0). Smoke prints `rustcrabc argv=1 sort=[1, 2, 3] answer=42` on
both.

### Workload 3 follow-ups: xsht and stuff CLIs (x86_64 Linux, musl), xgit CLI (aarch64 Linux, musl)

`xsht` (xsh source `0a7fcdc96`, `verification` profile `opt-level 2, lto false, codegen-units
64`, `-Z build-std=std -Z build-std-features=optimize_for_size`, default `xsht` features
(`allocator-bun`, `native-tests`) with the distribution rustflags
`-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=x86-64-v3
-Cforce-unwind-tables=no -C target-feature=+crt-static` plus the `--defsym`, `--build-id=sha1`,
`--icf=safe` link args, rustc 1.102.0-nightly (5b7b37aef 2026-11-08)): built in
`xsh-test:3d56101fa395572f` with the xsh bundle's clang `--ld-path` logging mold shim, 267-line
argv; 215 direct file inputs = 16 `.o` (39,016 B, captured rustc CGU/temp objects) + 199 `.rlib`
(130,656,240 B) = 130,695,256 B, plus search-resolved `-lunwind` (`/opt/llvm/lib/libunwind.a`,
132,782 B, SHA `3ab7ab25…`) and `-lc` (`/opt/llvm/lib/musl/libc.a`, 2,403,614 B, SHA
`d43d8385…`), and five rustc CRT objects (`rcrt1.o`, `crti.o`, `crtbeginS.o`, `crtendS.o`,
`crtn.o`) copied to host scratch at identical bytes. The `-L/root/.rustup/...` search path only
resolves in the image, so the link rounds ran inside `xsh-test:3d56101fa395572f` (root) with
`/home/josh/w2` mounted at the same path.

`stuff` (repo `a52517ef`, `release` profile, `cargo build --locked --release --target
x86_64-unknown-linux-musl -p stuff --bin stuff`, same image/shim): 152-line argv; 95 direct file
inputs = 10 `.o` (177,376 B) + 85 `.rlib` (41,152,784 B) = 41,330,160 B, plus 19 explicit
toolchain std rlibs under `/root/.rustup` (resolved in the image), the same search-resolved
`-lunwind`/`-lc` (SHA above), and the same five copied rustc CRT objects.

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `xsht` | mold 3.1.0 | 0 | 48,164,960 | `e45b36a7aad10f89cdfcb25c585191e890ccaa4678348c6cbcf637ca2d717adc` |
| `xsht` | xld hybrid main `7e1b03d` | 0 | 47,020,160 | `eea3c2ac7f6c1c6570ebce045a919f5f388d91e54ad1b7dacea8e7c42e1655b1` |
| `stuff` | mold 3.1.0 | 0 | 14,225,232 | `d3ce7308fe5bfeaa7147d82836596390abe32af977948237480e283e54fbaf3a` |
| `stuff` | xld hybrid main `7e1b03d` | 0 | 13,660,920 | `c59dcc2c694c625fe6c7e85a15418b97759dc6a7dcfe63da621222876cf5a5ff` |

xld is 1,144,800 B smaller on `xsht` (-2.38 %) and 564,312 B smaller on `stuff` (-3.97 %).
Timing (2 alternating rounds, wait4 harness inside `xsh-test`, mold `--no-fork`):

| product | linker | round | wall s | user s | sys s | max RSS KB | load1 |
|---|---|---|---|---|---|---|---|
| `xsht` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.46 / 0.24 | 0.85 / 0.72 | 4.89 / 3.04 | 236,592 / 238,920 | 30.17 / 25.72 |
| `xsht` | xld hybrid | 1 / 2 | 24.64 / 23.29 | 24.07 / 22.64 | 0.54 / 0.45 | 1,068,448 / 1,068,984 | 30.17→25.65 / 25.65→25.72 |
| `xsht` | xld interpreted | 1 | 251.97 | 249.21 | 1.02 | 1,024,604 | 15.16→30.08 |
| `stuff` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.55 / 0.34 | 0.24 / 0.22 | 2.99 / 5.22 | 107,524 / 105,868 | 13.80 / 13.69 |
| `stuff` | xld hybrid | 1 / 2 | 6.15 / 5.37 | 5.13 / 5.14 | 0.16 / 0.17 | 455,336 / 459,528 | 13.80→13.93 / 13.93→13.69 |

An earlier `xsht` hybrid pass at load1 6.8–8.7 measured 19.59 / 20.58 s wall, 19.13 / 20.13 s
user, 0.42 / 0.43 s sys and 1,070,876 / 1,071,212 KB RSS (the paired mold row in that pass
predates `--no-fork` and is not used).

`xsht` xld phases (`XLD_TIMING`, 10 ms ticks, r1, 195 ticks = 19.50 s CPU): `enter` 24, load 3,
**select 119** (1.19 s), prepass 35, **gc 197** (1.97 s), **icf 417** (4.17 s), merge 53, resolve
118, **dynamic 397** (3.97 s), resolve2 5, **layout 345** (3.45 s), relocate 166, pack 3, emit
37, stamp 14, publish 17; RSS 230 MB after load, 551–582 MB after select, 725 MB after icf,
875 MB after dynamic, peak 1,071 MB after emit. This 130.7 MB input (199 rlibs) is 1.24x workload
1's 105.7 MB object bytes and takes 19.6–20.6 s and 1.07 GB RSS vs workload 1's 13.2–14.5 s and
1.02 GB — roughly linear time, slightly higher RSS (the phases that dominate shifted from
ICF alone to ICF/dynamic/layout/gc). `stuff` xld phases (r1, 525 ticks = 5.25 s CPU): `enter` 27,
load 3, select 38, prepass 12, gc 60, icf 0, merge 38, resolve 33, dynamic 98, resolve2 2,
layout 135, relocate 57, pack 1, emit 11, stamp 5, publish 5; peak RSS 457 MB after emit
(457/455 MB in both rounds).

xld hybrid vs interpreted on `xsht`: 12.5x wall, 12.7x user CPU, similar RSS (1.07 GB vs
1.02 GB).

Compatibility: `verify.xsh` exit 0 on all four outputs. `compare.xsh` exits 1 on both products
with only `section missing or different in candidate: .relro_padding:8:3` (no other section or
segment delta; `.gnu.hash`, `.dynsym`, `.dynstr`, `.got.plt` present in both). readelf deltas
(mold → xld): `xsht` program headers 11 → 10 (4 → 3 PT_LOAD; TLS 0x38a8/0x3a60 unchanged;
GNU_RELRO 0x66720/0x66748 → 0x66708/0x66a48), sections 36 → 35, entry `0x3719c0` → `0x373780`,
`.text` 33,312,497 → 33,312,305 B (-192), `.rela.dyn` 688,152 → 688,080 B (28,673 → 28,670
`R_X86_64_RELATIVE`), `.got` 48,936 → 48,928, `.symtab` 64,206 → 57,973, `.strtab` 9,251,287 →
8,247,957 B, `.dynamic` 0x170 → 0x160 and `.dynamic` `sh_link` valid (5), `.rodata.cst16`
+2,160, `.rodata.cst32` +2,304, `.rodata.cst4` +560, `.rodata.cst8` +208, `.rodata.str1.1`
+2,447 (merged-table layout order); `stuff`: program headers 10 → 9 (TLS 0x48/0x90 unchanged;
GNU_RELRO 0208f8/021108 → 021fe0/023d1c), sections 33 → 32, entry `0x20c4f0` → `0x2132b0`, `.text`
0x8a8a08, `.rodata` 0xa2a0c, `.data` 0xc98, `.bss` 0x1cd4 unchanged, `.rela.dyn` 210,312 →
210,192 B (8,763 → 8,758 relative), `.got` 22,000 → 21,992, `.symtab` 23,892 → 21,139, `.strtab`
2,289,859 → 1,760,954 B, `.dynamic` 0x150 → 0x140 (`sh_link` valid 4), `.rodata.cst16` +1,408,
`.rodata.cst32` +1,248, `.rodata.cst4` +200, `.rodata.cst8` +472, `.rodata.str1.1` +24,891.
Neither emits a readelf warning. Behavior: identical stdout/stderr/exit for `xsht --version`
(`xsht 0.0.1`), `xsht --help` (10,685 B), and `--startup`, `check`, `ast`, `highlight` on a
trivial `print (1 + 2)` script (identical stdout/exit; the `check` stderr timing line can round
differently); `stuff --version` (`stuff 0.1.0 (revision not recorded)`) and
`stuff --help` (8,718 B) identical. No refusals or diagnostics; no xld defects found in
workloads 2 or 3.

#### Workload 3 follow-up: xgit CLI (aarch64 Linux musl, native arm64 container)

Built from `git archive` of xgit `bc931321` in the arm64 `xgit-linux-arm64:latest` image
(rustc 1.102.0-nightly, `cargo build -q -p xgit-cli` debug profile, `CARGO_NET_OFFLINE=true`,
`CARGO_HOME=/work/cargo`, source read-only) with the xsh bundle's logging mold shim mounted as
the clang `--ld-path` target. The image's rustc/clang target produced a **static ET_EXEC**
(`-static`, no `-pie`, no `.dynamic`/`.rela.dyn`), unlike the x86_64 xgit receipt's static PIE.
The build's own product (linked by the image's mold 3.0.0) is 25,003,960 B, SHA
`d8174affb116dc9b…`. Captured argv: 261 lines, 227 direct files = 190 `.o` (12,067,536 B, with
the 185 captured temp objects mapped to their saved copies) + 37 `.rlib` (62,304,126 B) =
74,371,662 B, plus search-resolved `-lunwind` (`/opt/llvm-musl/lib/libunwind.a`, 140,644 B) and
`-lc` (`/opt/llvm-musl/lib/musl/libc.a`, 2,410,276 B), and 24 explicit toolchain CRT/rlib
paths under `/root/.rustup`. Oracle mold 3.1.0 (`54645248…`, binary SHA `a74abdf1…`, run in the
xgit image with `--no-fork`): exit 0, 25,003,696 B, SHA
`c820d4256a6a9cd4717b0e89155e11c8a4231dafc879207e733b008aff85b8aa`; candidate xld hybrid
(`394cd78` = `7e1b03d` src): exit 0, 24,924,048 B, SHA
`aaed385b0a4f0a5cb2178959c9d8834ea6c5ba3bfd7afd1157239b69777d0024` (-79,648 B, -0.32 % vs
mold 3.1.0; -79,912 B vs the mold 3.0.0 build product).

Timing (2 alternating rounds, wait4 harness, load1 0.12–0.26): mold 3.1.0 `--no-fork` 0.17 /
0.19 s wall, 0.27 / 0.24 s user, 0.24 / 0.33 s sys, 215,736 / 217,508 KB RSS; xld hybrid 4.70 /
4.61 s wall, 4.40 / 4.34 s user, 0.19 / 0.16 s sys, 462,012 / 463,492 KB RSS (~25x wall, ~17x
user CPU, 2.1x RSS; the x86_64 xgit receipt's 4.1 MB mold RSS was the default fork parent).

`verify.xsh` exit 0 on both; `compare.xsh` exits 1 with exactly the two expected static-Exec
deltas from workload 1's musl static Exec: `segment signatures differ` (candidate lacks
PT_GNU_RELRO; reference `... 7:4 1685382480:4 1685382481:6 1685382482:4` vs candidate
`... 7:4 1685382480:4 1685382481:6`) and `section missing or different in candidate:
.relro_padding:8:3`. (That gap is fixed by `bec088b`; the re-run in the hardening follow-up below has
`compare.xsh` equivalent semantics.) readelf deltas (mold → xld): program headers 9 → 7 (4 → 3 PT_LOAD, no
PT_GNU_RELRO; TLS 0x40/0x78 unchanged), sections 36 → 34 (no `.relro_padding`, `.got.plt`),
entry `0x2ce460` → `0x2d1300`, `.text` 0x293918 → 0x293914 (-4 B), `.rodata` 0x2101c and
`.data` 0xbb0 / `.bss` 0x18c9 unchanged, merged tables `.rodata.cst16` +288, `.rodata.cst32`
+192, `.rodata.cst4` +32, `.rodata.cst8` +392, `.rodata.str1.1` +11,403, `.got` 376 → 600,
`.symtab` 38,764 → 38,930 entries (930,336 → 934,320 B), `.strtab` 1,688,525 → 1,593,929 B;
no readelf warnings. Smoke (the xgit builtin plumbing sequence: `--version`, `--list-cmds=builtins`,
`hash-object -w`, `cat-file -t/-p`, `mktree`, `commit-tree`, `ls-tree`, `check-ref-format`,
`stripspace`, `var` in a fresh repository) gives byte-identical stdout and exit 0 on both.
No refusals or diagnostics.

### Workload 4: fleet CLIs — jaq and fz (x86_64 Linux, musl)

Products: `jaq` (the jq implementation, `laputa-systems/jaq` `c9d8dcf6ed646fffca4eac3d6e013f0d2023449a`:
`jaq-core`, `jaq-std`, `jaq-json`, `jaq-fmts`, `jaq-all` and the `jaq` CLI crate) and `fz` (the
fzy-compatible selector, `laputa-systems/fz` `f1233c344cc512ca2a7c4321d5a5878d8612ff81`, the
`laputa-fz` package's `fz` bin), both built in `xsh-test:3d56101fa395572f` with `cargo build
--locked --release --target x86_64-unknown-linux-musl -p <package> --bin <bin>` (rustc
1.102.0-nightly (5b7b37aef 2026-11-08); `TARGET=x86_64-unknown-linux-musl`,
`CC_x86_64_unknown_linux_musl=/usr/bin/clang-23`, `CFLAGS` `--target=x86_64-unknown-linux-musl
-I/usr/include -march=x86-64-v3`) through workload 3's logging clang/mold shim, which logs the
final link argv and captures rustc's temporary CGU objects. The image's mold is 3.1.0
(`54645248…`): both build products hash identically to the oracle mold 3.1.0 output below, so
the build link and the oracle link agree.

`jaq`: 113-line captured argv (the release profile sets `strip = true`, `codegen-units = 1`):
8 `.o` (1,986,048 B: 3 captured temp CGU objects + the 5 rustc CRT objects) + 67 `.rlib`
(33,771,206 B) = 35,757,254 B direct inputs plus `-lunwind`/`-lc` via the image's `-L` paths;
options `-static -pie --no-dynamic-linker -z now -z relro --hash-style=gnu --eh-frame-hdr -z
text --as-needed -Bstatic -Bdynamic --gc-sections -z noexecstack -O1 --strip-all`. `fz`:
80-line argv: 42 `.o` (4,454,720 B: 37 captured temp objects + 5 CRT) + 1 `.rlib` (5,162,068
B) = 9,616,788 B direct inputs + `-lunwind`/`-lc`; `--gc-sections`/`-O1` etc. without
`--strip-all` (fz's release profile keeps its symbols). Argv rewrite: `-o` → `$W/out/<bin>`,
the captured temp objects → `$W/link/objects/<sha256>_<name>`, the five `/root/.rustup` CRT
objects copied to `$W/rustup-crt/`; the remaining `/root/.rustup` rlibs resolve inside the
image. Candidate: xld hybrid main `40f5e35` (`~/w2/bin/xld-hybrid-40f5e35`, 111,231,224 B),
oracle: mold 3.1.0 `--no-fork` (`~/w2/bin/mold-3.1.0`); both run inside the image with
`/home/josh/w2` mounted at the same path (`--cpus 1 --memory 6g`, host load1 9.64–9.91).

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `jaq` | mold 3.1.0 | 0 | 3,938,120 | `36948a21a9cebcfc9ae3992e475c8403bf5125e9ed01e7be2698e977651f327f` |
| `jaq` | xld hybrid `40f5e35` | 0 | 3,956,200 | `1e532c16a751813ede1adb9fdd858875680739fe4d22c773bd7f574a8260cc30` |
| `fz` | mold 3.1.0 | 0 | 2,606,712 | `df6a54a5e99ceb984c2f24e8ea0b68dbe46ed9f320b5f1f2bae7abf5a5d8193e` |
| `fz` | xld hybrid `40f5e35` | 0 | 2,572,504 | `207a861f7c62f29a51fbb64ec58b960674ab90551b8a20e91f971849c7f4135d` |

xld is 34,208 B smaller on `fz` (-1.31 %) and 18,080 B larger on `jaq` (+0.46 %: the
mixed-string/const table difference — `.rodata.str1.1` 0xa009 → 0xdbc2, `.rodata.cst8`
0xe08 → 0x10d8, `.rodata.cst32` 0x3a0 → 0x580, `.rodata.cst4` 0x2d0 → 0x380 — same layout-order
effect as workload 3's merged tables; the other sections match).

Timing (2 alternating rounds, wait4 harness inside `xsh-test:3d56101fa395572f`, `--cpus 1
--memory 6g`, host load1 9.64–9.91):

| product | linker | round | wall s | user s | sys s | max RSS KB |
|---|---|---|---|---|---|---|
| `jaq` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.62 / 0.03 | 0.02 / 0.02 | 0.41 / 0.01 | 43,924 / 45,304 |
| `jaq` | xld hybrid | 1 / 2 | 1.65 / 1.70 | 1.52 / 1.60 | 0.09 / 0.08 | 237,524 / 238,344 |
| `fz` | mold 3.1.0 `--no-fork` | 1 / 2 | 0.05 / 0.04 | 0.01 / 0.01 | 0.01 / 0.03 | 28,012 / 27,304 |
| `fz` | xld hybrid | 1 / 2 | 0.61 / 0.62 | 0.54 / 0.55 | 0.05 / 0.04 | 146,476 / 146,756 |

(The round-1 `jaq` mold wall includes its 0.41 s sys first-page cost; round 2 is warm.)
`jaq` xld phases (`XLD_TIMING`, 10 ms ticks; r1 159 ticks = 1.59 s CPU, r2 166): r1 `select`
12, `prepass` 3, `gc` 36, `icf` 0, `merge` 14, `resolve` 7, `dynamic` 26, `layout` 8,
`relocate` 21, `emit` 1, `stamp` 2, `publish` 2; peak RSS 237,952 KB. `fz` xld phases (r1 57
ticks = 0.57 s CPU): `select` 4, `gc` 2, `merge` 6, `resolve` 1, `dynamic` 4, `layout` 1,
`relocate` 9, `stamp` 1; peak RSS 146,476 KB.

Compatibility: `verify.xsh` exit 0 on all four outputs. `compare.xsh` on `fz` exits 0 —
**equivalent semantics** (segments 10, sections 38, symbols 1,896, entry 112576): with the
`da2fb60` relro padding fix the candidate now emits the donor's `.relro_padding`, so the
earlier `.relro_padding` section line is gone. `jaq`'s outputs are stripped (`--strip-all`,
no `.symtab`), so `compare.xsh` refuses both ("no .symtab", "no defined `_start`/`main`
symbol"); structural comparison is by readelf. readelf deltas (mold → xld): `jaq` program
headers 10 → 10, sections 33 → 33, entry `0xd4ff0` → `0xd96b0`, `.rela.dyn` 0x1f9b0 → 0x1f938,
`.dynamic` 0x150 → 0x140, `.got` 0x23d0 → 0x23c8, `.text` 0x2d6535, `.data` 0x11f0, `.bss`
0x17f0 unchanged, `.relro_padding` 0x4e8 → 0xe40 (the page skew from `.data` offset 0x3bfb20 →
0x3c41c0), the merged tables above; `fz` program headers 10 → 10, sections 38 → 38, entry
`0x1b7c0` → `0x1bfb0`, `.rela.dyn` 0x54c0 → 0x5448, `.dynamic` 0x150 → 0x140 (`sh_link` valid
4), `.got` 0xa80 → 0xa78, `.symtab` 1,896 → 1,562 entries (0xb1c0 → 0x9270 B), `.strtab`
0x2155a → 0x1a72b, `.text` 0x633e6, `.rodata` 0x6f60, `.data` 0xb90, `.bss` 0x1770
unchanged, `.relro_padding` 0xb50 → 0x378, `.data` offset 0x814b0 → 0x81c88 (page-skewed as
the donor). Neither emits a readelf warning. Behavior: byte-identical stdout/stderr/exit for
`jaq --version` (`jaq 3.2.0`), `jaq --help` (2,772 B), and four filter runs (`[.a[] * 2,
(.b | ascii_upcase)]`, `-s add`, `-c map(.+1)`, `-n 1+2`); `fz --version`, `fz --help`
(identical bytes), and `seq 1 10 | fz 5` filtered output. No refusals or diagnostics.

#### Workload 4 follow-up: fz CLI (aarch64 Linux musl, native arm64 container)

`fz` from the same source commit (`f1233c34…`) built inside the arm64
`xsh-test:3d56101fa395572f` image with the same cargo recipe (`target
aarch64-unknown-linux-musl`; rustc for that target passes `-static` without `-pie`, so the
product is a static **Exec**, not a static PIE; `-m aarch64linux`; the clang-23 shim warns
`argument unused during compilation: '-no-pie'`). 77-line argv: 42 `.o` (the 37 captured
temp objects + 5 CRT) + 1 `.rlib` (`libc`, the one archive resolved on this target) = the
same 9,616,788 B of direct inputs as x86_64 plus `-lunwind`/`-lc` via the image's `-L`
paths; capture rewrite as above (this run's paths are `/w4/fz/...`). Mold 3.1.0 for arm64
(`a74abdf1…`, `/opt/laputa/mold/bin/mold` in the arm64 image) is the oracle; the candidate is
xld main `68ba0d3` **interpreted** (`/opt/xsh/xsh /xld/src/main.xsh`, the `xsh` from
`xld-lab:cb1dd505a5154b58`, XSH 7c7137dd1; no arm64 hybrid native-program is built) inside
the arm64 `xsh-test` image with `--cpus 1 --memory 6g`, host load1 1.6–2.0.

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `fz` | mold 3.1.0 | 0 | 2,773,328 | `28814fab2d535534c1cd2957e3c11e93c50bf0b51930d85ad8fe833aab395e6d` |
| `fz` | xld interpreted `68ba0d3` | 0 | 2,763,288 | `476c1f9a547406f1b54736d9d29893ebf1f593bcc4053451e70da8c669281f1d` |

xld is 10,040 B smaller (-0.36 %). Timing (2 alternating rounds, wait4 harness): mold
`--no-fork` 0.05 / 0.05 s wall, 0.00 / 0.01 s user, 0.01 / 0.01 s sys, 36,840 / 36,888 KB
RSS; xld interpreted 7.81 / 6.76 s wall, 7.26 / 6.46 s user, 0.19 / 0.06 s sys, 630,756 /
127,848 KB RSS (the first round pays the cold start; no hybrid row on arm64).

Compatibility: `verify.xsh` exit 0 on both. `compare.xsh` exits 1 with the two known
static-Exec deltas from workload 3's xgit (and workload 1's musl static Exec): `segment
signatures differ` (candidate lacks the trailing `PT_GNU_RELRO` group: reference `… 7:4
1685382480:4 1685382481:6 1685382482:4` vs candidate `… 7:4 1685382480:4 1685382481:6`) and
`section missing or different in candidate: .relro_padding:8:3` — mold applies `-z relro` to
a static Exec, xld only to PIE/Exec outputs (recorded, not new; fixed by `bec088b`, re-run in
the hardening follow-up below). readelf deltas (mold → xld):
program headers 9 → 7 (4 → 3 PT_LOAD, no PT_GNU_RELRO), sections 33 → 31 (no `.got.plt`,
`.relro_padding`), entry `0x226430` → `0x226c10`, `.text` 0x5b548, `.rodata` 0x560a, `.data`
0xb80, `.bss` 0x1779 unchanged, `.rodata.str1.1` 15,369 → 17,510 B (merged-table layout
order), `.got` 0x160 → 0x170, `.symtab` 4,341 → 4,291 entries (0x196f8 → 0x19248 B),
`.strtab` 123,235 → 112,535 B; no readelf warnings. Smoke: `fz --version`, `fz --help`
(1,251 B) and `seq 1 10 | fz 5` byte-identical between mold and xld.

### Hardening follow-up: aarch64 fleet rows with the static-Exec RELRO fix (`bec088b`)

Run after the hardening gate landed (`e61b032`): the pending ARM64 rows (`xsht`, `stuff`, `jaq`)
plus the two static-Exec rows whose layout the fix changes (`fz`, `xgit`), all on arm64 inside
one `xsh-test:latest` container on sentry (`DOCKER_CONTEXT=ctrs`, `--cpus 8 --memory 12g`;
rustc 1.102.0-nightly (5b7b37aef 2026-11-08), cargo 1.102.0-nightly, clang 23.1.5, mold 3.1.0
`a74abdf1…` at `/opt/laputa/bin/mold`). Sources are `git archive` of the receipt commits (`fz`
`f1233c34…`, `jaq` `c9d8dcf6…`, `xgit` `bc931321`, `stuff` `a52517ef`, `xsh` `0a7fcdc96`)
copied in per-subtree with `docker cp`, built with cargo through the logging mold shim (clang-23
`--ld-path` → mold-shim; its captured argv and temp objects are rewritten as above:
`objects/<sha>_<name>`, `-o` → `/ws/out/<product>-<linker>`). Recipes: `fz`/`jaq`/`stuff`
`cargo build --locked --release --target aarch64-unknown-linux-musl -p <pkg> --bin <bin>`
(CC clang-23, `CFLAGS --target=aarch64-unknown-linux-musl -I/usr/include`); `xgit`
`cargo build -q -p xgit-cli --target aarch64-unknown-linux-musl` (debug profile, default
incremental, so the link line carries 185 captured temp CGU objects as before); `xsht`
`cargo build --locked --profile verification -Z build-std=std -Z build-std-features=optimize_for_size --target aarch64-unknown-linux-musl -p xsht --bin xsht`
with the dist rustflags for aarch64 (`-Zlocation-detail=none -Zunstable-options
-Cpanic=immediate-abort -C target-cpu=generic -C target-feature=+aes,+sha2
-Cforce-unwind-tables=no -C target-feature=+crt-static -C link-arg=--defsym=__isoc23_sscanf=sscanf
-C link-arg=--defsym=__isoc23_strtol=strtol -C link-arg=--build-id=sha1 -C link-arg=--icf=safe`,
`CFLAGS ... -march=armv8-a+crypto -fno-asynchronous-unwind-tables -fno-unwind-tables`). The
build product is linked by the shim's real mold 3.1.0, so each oracle re-link is a byte
reproduction of the build. Oracle: mold 3.1.0 `--no-fork`. Candidate: xld main `e61b032`
**interpreted** — the arm64 `xsh` of `release-72cf45b24` (25,093,192 B `5522a8d7…`, extracted
from `xld-lab:f96f026113791b92`) runs `/ws/xld/src/main.xsh` with the checkout and
`xsht-config.ini` inside the container; no arm64 hybrid native-program is built. Timing is 2
alternating rounds (round 1 mold then xld, round 2 reversed), wait4 harness; container
`/proc/loadavg` 0.4–2.4 after round 2 (host load1 20–25).

| product | linker | exit | bytes | SHA-256 |
|---|---|---|---|---|
| `fz` | mold 3.1.0 | 0 | 2,773,328 | `28814fab2d535534c1cd2957e3c11e93c50bf0b51930d85ad8fe833aab395e6d` |
| `fz` | xld `e61b032` | 0 | 2,763,504 | `186a7f244975839676e1e6940a57e01bbe09f4860271f131d65541908a23ec94` |
| `jaq` | mold 3.1.0 | 0 | 3,364,960 | `9f152e039d939da858d15e0501f0a142a5eb6728e7c1510e90d4a504aa6615d4` |
| `jaq` | xld `e61b032` | 0 | 3,382,904 | `e2a5066b2be803e1019f1b3dcc07d4350ec70aa4303bb22b51f103aa00d2d64f` |
| `stuff` | mold 3.1.0 | 0 | 12,968,016 | `de71f9a294fc1e18842ffe992ed1f06213656663be5cb7d0c323c88693ddab6e` |
| `stuff` | xld `e61b032` | 0 | 12,660,648 | `5345667fb14a32467a9c48f644e08d37f87295b1758914c4cec5e577c72e7bc6` |
| `xsht` | mold 3.1.0 | 0 | 41,653,304 | `219a6a62a3563d534e20b428195a119e888fd37486d1856c362b50b7ab203e50` |
| `xsht` | xld `e61b032` | 0 | 41,058,320 | `c444a8744ec03b44985e549aaa9c7655c7281961f25c628966ebcb808a079ad9` |
| `xgit` | mold 3.1.0 | 0 | 24,999,424 | `0a3b48f0c657c6366b935a3f102c4d87bc5507b118195cd102e9eefb103f5a30` |
| `xgit` | xld `e61b032` | 0 | 24,919,632 | `160ce07fe074cce3355b0f7b331631b3701fe71f47d0c7386c39d1124f4bf2fc` |

xld is 9,824 B smaller on `fz` (-0.35 %), 17,944 B larger on `jaq` (+0.53 %: the mixed
string/const merged-table layout order, as on x86_64), 307,368 B smaller on `stuff` (-2.37 %),
594,984 B smaller on `xsht` (-1.43 %) and 79,792 B smaller on `xgit` (-0.32 %; the earlier
xgit arm64 receipt's xld was 24,924,048 B and its mold 25,003,696 B — those were built in the
xgit image's own rustc; this re-run uses the xsh-test image's rustc and the fix's layout, so
compare within this table). The pre-fix `fz` aarch64 xld output was 2,763,288 B; the fix adds
the RELRO layout (+216 B).

Timing (`round 1 / round 2`, wall s, then user/sys s and max RSS KB):

| product | linker | wall s | user / sys s | max RSS KB |
|---|---|---|---|---|
| `fz` | mold 3.1.0 `--no-fork` | 0.04 / 0.02 | 0.04/0.05, 0.06/0.01 | 54,700 / 58,324 |
| `fz` | xld interpreted | 8.19 / 5.03 | 8.00/0.21, 5.01/0.02 | 632,832 / 67,276 |
| `jaq` | mold 3.1.0 `--no-fork` | 0.04 / 0.04 | 0.06/0.03, 0.07/0.04 | 94,748 / 95,128 |
| `jaq` | xld interpreted | 16.32 / 12.77 | 16.24/0.09, 12.72/0.05 | 154,176 / 149,984 |
| `stuff` | mold 3.1.0 `--no-fork` | 0.06 / 0.06 | 0.11/0.07, 0.12/0.10 | 146,548 / 145,324 |
| `stuff` | xld interpreted | 46.36 / 53.09 | 46.19/0.18, 52.84/0.25 | 290,096 / 288,280 |
| `xsht` | mold 3.1.0 `--no-fork` | 0.08 / 0.12 | 0.25/0.10, 0.37/0.12 | 273,356 / 276,996 |
| `xsht` | xld interpreted | 135.19 / 167.27 | 134.66/0.56, 166.60/0.69 | 714,084 / 714,524 |
| `xgit` | mold 3.1.0 `--no-fork` | 0.06 / 0.05 | 0.11/0.13, 0.12/0.11 | 172,980 / 171,360 |
| `xgit` | xld interpreted | 48.60 / 67.66 | 48.45/0.15, 67.48/0.18 | 311,944 / 305,972 |

(The arm64 xld rows are interpreted: no arm64 hybrid native-program exists; the `fz` round-1
RSS includes the first interpreter start.)

Compatibility (with the hardening checks of `56915d6`): `verify.xsh` exit 0 on all ten
outputs. `compare.xsh`: **equivalent semantics** on `fz` (segments 9, sections 33, symbols
4,341, entry 2253872), `stuff` (9, 28, 49,965, 4,062,320), `xsht` (10, 30, 140,841, 4,717,568)
and `xgit` (9, 36, 38,771, 2,942,560) — the two static Executables (`fz`, `xgit`) now carry
the donor's `PT_GNU_RELRO` + `.relro_padding` and match its segment signature, so the earlier
static-Exec delta lines are gone. `jaq` is stripped (`--strip-all`, no `.symtab`), so
`compare.xsh` refuses both ("no .symtab", "no defined `_start`/`main`"); structural comparison
by readelf. readelf deltas (mold → xld):

- `fz`: program headers 9 → 9 (4 `PT_LOAD`, `PT_TLS` 0x40/0x60, `PT_GNU_STACK`, `PT_GNU_RELRO`
  at 0x2921c8, memsz 0xe688 → 0xde38), sections 33 → 32 (no `.got.plt`), entry `0x226430` →
  `0x226c80`, `.text` 0x5b548, `.data` 0xb80, `.bss` 0x1779 unchanged, `.got` 0x160 → 0x170,
  `.relro_padding` 0xb880 → 0xb038, `.symtab` 0x196f8 → 0x19260, `.strtab` 0x1e163 → 0x1b797.
- `jaq`: program headers 9 → 9, sections 28 → 27 (no `.got.plt`), entry `0x2c6720` →
  `0x2cad30`, `.text` 0x26a778 → 0x26a774 (-4 B), `.got` 0x378 → 0x3e0, `.relro_padding`
  0xc240 → 0x7be0, `.data` 0x11d8 and `.bss` 0x17d9 unchanged; stripped.
- `stuff`: program headers 9 → 9, sections 28 → 27, entry `0x3dfc70` → `0x3e69e0`, `.text`
  0x7520b8, `.data` 0xc78, `.bss` 0x1cf5 unchanged, `.got` 0x448 → 0x548, `.relro_padding`
  0x2f20 → 0xc0c8, `.symtab` 0x124c38 → 0x123348, `.strtab` 0x1fae0a → 0x1aa833.
- `xsht`: program headers 9 → 9, sections 30 → 29, entry `0x47fc00` → `0x480a40`, `.text`
  0x1942d68 → 0x19428f4 (-1,140 B), `.got` 0x7d0 → 0x968, `.relro_padding` 0x30d0 → 0x2590,
  `.data` 0x7828, `.bss` 0x4175f9 unchanged, `.symtab` 0x3393d8 → 0x3354a8, `.strtab`
  0x86af61 → 0x7dcfad.
- `xgit`: program headers 9 → 9 (4 `PT_LOAD`, `PT_TLS` 0x40/0x78, `PT_GNU_RELRO` at
  0x572458, memsz 0x2dba8 → 0x2ad78), sections 36 → 35 (no `.got.plt`), entry `0x2ce660` →
  `0x2d1490`, `.text` 0x293df8 → 0x293df4 (-4 B), `.tdata` 0x40 and `.tbss` 0x38 unchanged,
  `.got` 0x178 → 0x258, `.relro_padding` 0xf130 → 0xc238, `.data` 0xbb0, `.bss` 0x18c9
  unchanged, `.symtab` 0xe32c8 → 0xe4288, `.strtab` 0x19c6a9 → 0x18507c.

Neither linker emits a readelf warning on these outputs (the rows above the `xgit`/`fz`
re-runs record the pre-fix deltas). Smoke, byte-identical between mold and xld: `fz --version`
and `--help` (1,251 B), and `seq 1 10 | fz 5` (both refused the positional argument the same
way); `jaq --version` (`jaq 3.2.0`) and `-n 1+2` → `3`; `stuff --version` (`stuff 0.1.0
(revision not recorded)`) and `--help` (8,718 B); `xsht --version` (`xsht 0.0.1`); `xgit
--version` (`git version 2.98.0 (xgit 0.1.0)`), `--list-cmds=builtins`, `hash-object -w` and
`cat-file -t` in a fresh repository (20-line stdout identical). No refusals or diagnostics from
xld on any of the five argv.
