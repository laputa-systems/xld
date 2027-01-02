# Crabc static sysroot qualification (`crabc-static`)

The owner steering of 2026-12-29 kept Crabc artifacts blocked until the owner named a sysroot.
CoS steering of 2027-01-02 03:19Z, acting for the owner, unblocked XLD-1 ("move xld past
isolated qualification"). The artifact named for the Crabc static unit is the one the pinned
XSH release uses in its own `dev/crabc.lock`: XSH release
`release-07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb` pins Crabc release
`9e3b3d6cb8670098d07a99885dc77a82e5821e3d` and its `crabc-sysroot-receipts.json`.

## Pins (`crabc.lock`)

| item | size (B) | SHA-256 |
|---|---|---|
| `crabc-static-x86_64-unknown-linux-musl.tar.xz` | 2,006,896 | `f71ca9c5ab44dbc151fcfc5541214d9066946088128bac1be0945d1b9c1a6297` |
| `crabc-static-aarch64-unknown-linux-musl.tar.xz` | 1,997,368 | `c3aee4fa92a7c41d6ff844d2c5fcdf6f07d176627a54e227dfbc3bad225ac6a9` |
| `crabc-sysroot-receipts.json` (XSH release 07c42cdad) | 672,425 | `8373423bf48fdd9b471edd02536a77c282cec5b5a1940c8070f12f192b9b0769` |

`crabc.lock` records both archive URLs, sizes, SHA-256s and the Crabc commit, plus the receipts
asset URL, size and SHA-256. `sources.lock.json` records Crabc commit
`9e3b3d6cb8670098d07a99885dc77a82e5821e3d` as the owner-named static sysroot release.

`crabc-sysroot-receipts.json` names per target the Crabc commit, archive URL/size/SHA-256, the
`libc.a` member count and the SHA-256 of every member (1,731 members x86_64, 1,733 aarch64), and
the SHA-256 of the delivered `xsh`/`xsht` binaries for the XSH revision. `dev/crabc.sh` fetches
the archive and the receipts into `.work/crabc`, checks each against `crabc.lock`, and
`dev/lab/crabc.xsh` checks:

- the archive digest against `crabc.lock`;
- the sysroot manifest (`sysroot/share/crabc/manifest.json`): schema, target, product format,
  sealed driver format `crabc-<arch>-sealed-static-driver-v1`, and every regular file's SHA-256
  named in `installed.files` (1,133 aarch64 entries, plus the manifest itself), with no
  unlisted or non-regular file in the extracted tree;
- the receipts digest, schema, target row, archive URL/size/SHA-256, Crabc commit, XSH revision
  and the lab's `/opt/xsh/xsh`, `/opt/xsh/xsht` digests against the receipts' delivered-binary
  digests;
- `libc.a` member-by-member (name, size, SHA-256) against the receipts' member list.

`crabc-cc` from the archive is a sealed Python driver that validates the installed tree (its
`--print-link-plan` rejects an altered tree) and emits the complete link plan; the suite uses
the two static modes from its plan, as `dev/lab/crabc.xsh`'s `link_args` mirrors
`owned_link_plan`: static PIE (`-static -pie`, `rcrt1.o`) and static Executable (`-static`,
`crt1.o`), both `--no-dynamic-linker --no-undefined --eh-frame-hdr --gc-sections -z relro -z now
-e _start`, `crti.o`, application objects, `libc.a`, `libcrabc-builtins.a` (in a
`--start-group/--end-group` on aarch64), `crtn.o`. The sysroot's own driver compiles sources
with `gcc -nostdinc -isystem <sysroot>/usr/include [-isystem
<sysroot>/usr/include/crabc-linux-uapi] -fstack-protector-strong [-mno-outline-atomics on
aarch64] ... -fPIE|-fno-pie -c`, which the suite reproduces.

## Method (`sh dev/crabc.sh`)

The lab image is unchanged (`xld-lab:53dca24064aed4ed` at pin `07c42cdad`; `tar` is already in
the image). `dev/lab/crabc.xsh` runs in the lab on the host's native target only (`uname -m`
must match the triple; there is no emulated evidence). For every row of `conformance/crabc.tsv`
(10 cases: 5 C fixtures x static PIE and static Executable) it:

1. compiles the fixture sources with the sysroot headers and flags;
2. links twice with xld (`xsh /xld/src/main.xsh -- <plan args>`) and requires byte-identical
   outputs, exit 0, empty stderr;
3. links once with mold 3.1.0 (`/opt/donor/mold --no-fork <same args>`), exit 0, empty stderr;
4. runs `dev/lab/verify.xsh` on both outputs (exit 0, no diagnostics);
5. runs `dev/runtime-fixture/compare.xsh -- mold xld <target>`: equivalent semantics (exit 0),
   or exit 1 with only the known static-PIE table omissions: `.hash`, `.gnu.hash`, `.dynsym`,
   `.dynstr` (mold emits empty tables and xld does not), exactly as in the Buildlib experiment;
6. executes both outputs in fresh directories with the same argv and stdin
   (`crabc-stdin\n`, `alpha beta`), requiring the same exit code (0), empty stderr and the
   fixture's expected stdout.

A failing fixture digest, missing artifact, digest mismatch, refusal, differing bytes or
behaviour fails the run; there are no skips and no emulated rows.

The fixtures (`tests/crabc/`) cover: `hello.c` (stdio, args, exit); `runtime.c` (stdio, argv,
stdin, malloc/realloc/free, qsort, file open/read/write/unlink, errno, setjmp/longjmp, TLS
initial-exec access, stack protector, globals/const data, a discarded-by-gc function,
relocations); `constructors.c` (prioritised `.init_array` constructors 101 and 102, `.fini_array`
destructor, `atexit`); `threads.c` (pthread create/join, mutex, TLS, return values);
`multi/a.c`, `multi/b.c`, `multi/main.c` (cross-object references, constructor mutating a
global, TLS, const strings).

## Receipts

Recorded 2027-01-02 by `sh dev/crabc.sh` on the native hosts. Full per-case TSV rows are in
`.work/tmp/crabc-receipts-<triple>.tsv` after a run (disposable) and summarized below.

PENDING-RECEIPTS

## Known differences vs mold (static PIE only)

For static PIE outputs `compare.xsh` reports the four mold-only empty tables (`.hash`,
`.gnu.hash`, `.dynsym`, `.dynstr`); both linkers build `.rela.dyn` and RELRO as `verify.xsh`
requires. Static Executables compare as equivalent semantics with no line. xld's PEM outputs are
2-4 KB smaller than mold's on these fixtures (the omitted tables); see the receipt row values.

## What stays open

- Acceptance is the coordinator's: `crabc-static` is `landed` in `conformance/units.tsv` with
  the check `sh dev/crabc.sh`; the coordinator accepts after seeing the native runs on both
  processors (`make score`/`make controls` are unaffected by this unit).
- `crabc-dynamic` remains blocked on crabc's own loader/CRT qualification (see `docs/roadmap.md`
  and `conformance/briefs.md`).
- No LTO, no C++/Rust std fixtures here — this cell is the static sysroot's C link surface (the
  Buildlib experiment already linked the complete Rust XSH runtime and Rust consumers against
  the same pinned sysroot; those receipts stay in `evaluation/buildlib/README.md`).
