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

## Workloads

Order follows the roadmap: (1) complete XSH runtime link, (2) Crabc-linked static PIE
binaries, (3) representative fleet binaries — xgit first, then xsht and stuff.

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
~150x. The mold rows of workload 2/3 and the xgit receipt below use `--no-fork` where noted;
the aarch64 `--no-fork` numbers are pending the sentry quiet window.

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
(see the mold fork-mode correction in the x86_64 section); `--no-fork` aarch64 numbers are
pending; xld hybrid at main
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

Remaining headroom (not done): `resolution.objects` and `layout` stay live through emit;
emit still builds `Entry` lists per symbol; relocation tables (33 MB) stay live through
serialize because clearing them earlier raised RSS (allocator residency); selection maps
are the largest early peak; a compact owned section-data representation would be a contract
change. XSH-side notes for the runtime lane: interpreter block-scoped slots live until
function return, `bytes.zero`/`bytes.concat` double-peak (Vec then Arc), zero-length
`bytes.slice` returns a view pinning the backing Arc, and the allocator retains freed pages
(mimalloc purge).
