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
  sealed driver format `crabc-<arch>-sealed-static-driver-v1`, the driver's two modes
  (`static-et-exec` with `crt1.o`/ET_EXEC, `static-pie` with `rcrt1.o`/ET_DYN), and every
  regular file's SHA-256 named in `installed.files` (1,133 aarch64 / 1,159 x86_64 entries,
  plus the manifest itself), with no unlisted or non-regular file in the extracted tree;
- the receipts digest, schema, target row, archive URL/size/SHA-256, Crabc commit, XSH revision
  and the lab's `/opt/xsh/xsh`, `/opt/xsh/xsht` digests against the receipts' delivered-binary
  digests;
- `libc.a` member-by-member (name, size, SHA-256) against the receipts' member list.

`crabc-cc` from the archive is a sealed Python driver that validates the installed tree before
emitting its link plan; the lab image has no Python interpreter, so the suite does not run
`crabc-cc` and instead validates the manifest itself and mirrors `owned_link_plan` in
`dev/lab/crabc.xsh`'s `link_args`: static PIE (`-static -pie`, `rcrt1.o`) and static
Executable (`-static`, `crt1.o`), both `--no-dynamic-linker --no-undefined --eh-frame-hdr
--gc-sections -z relro -z now -e _start`, `crti.o`, application objects, `libc.a`,
`libcrabc-builtins.a` (in a `--start-group/--end-group` on aarch64), `crtn.o`. The suite
reproduces the driver's compile flags with the lab's gcc: `gcc -nostdinc -isystem
<sysroot>/usr/include [-isystem <sysroot>/usr/include/crabc-linux-uapi]
-fstack-protector-strong [-mno-outline-atomics on aarch64] -O2 -fPIE|-fno-pie -c`.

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

### x86_64 (threadripper, native x86_64 lab, gcc 15.2.0)

`sh dev/crabc.sh` at `3b321f8` (rerun at the branch head; the same rows as the `4cfd9f4` run — byte-identical xld and mold outputs):

# crabc-static	target=x86_64-unknown-linux-musl	revision=3b321f8a940f960d845de463c6bdb08f065de73e	xsh=xsh 0.0.1 (07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb)	gcc=gcc (Alpine 15.2.0) 15.2.0	archive_sha256=f71ca9c5ab44dbc151fcfc5541214d9066946088128bac1be0945d1b9c1a6297	archive_size=2006896	receipt_sha256=8373423bf48fdd9b471edd02536a77c282cec5b5a1940c8070f12f192b9b0769	manifest_sha256=488ee8a609fa10ed9b49404a105bf687d7290be6ae74b8225841000a8e400e7f	libc_sha256=d59530f271f89f6c42ff5c0e762b1907de5fe3cd67ff9c3896a9759ba16fbe7c	libc_members=1731	crt1_sha256=c75ea63d4832caff482a61e26c9f8b4076b4b525559cfb072664c1536eb6154c	rcrt1_sha256=c8732e143fd4066b32882517a62ff83d740fd44f91ebd439108c9a9681f02f8a	crti_sha256=9bda34fda969c0b4cf0350de0189b8cd37b7c9379d8b3fbe3f8895edb8831633	crtn_sha256=9dea13a20c3124acf563554340037584f4fdf5c097e6569b924637754b3b062a	builtins_sha256=214bc43231e77a83e72223c692961f2bcbf905e16a6d78e4b1487d9e5d8f6286	unwind_sha256=48c22269a07b20440e7335bfed764461b2ef2f8680ca117fe8aabeb7d290a11c	cases_sha256=89f8dd66fb6f206d2a6039a5a4a0577ede328e5c771ec7e8f8f9de3410487e65

| case | mode | xld bytes | xld SHA-256 | mold bytes | mold SHA-256 | compare | det | verify | behavior |
|---|---|---|---|---|---|---|---|---|---|
| `hello-pie` | static-pie | 302,648 | `611f5e84a4c773ae67bf000043a957a9dff9a7b3f181c00b0778814293bb29a6` | 306,568 | `e1ce2916f8e54d4e02f626650b1a011cc2f54f215a0fcca771406048f69af733` | known-tables(3) | true | pass | pass |
| `hello-exec` | static-et-exec | 290,496 | `f24fbcfc211f0f5cdf4e5683764d7f39d71d2e5d5d4707dce8c03c7e56a80e6c` | 293,280 | `ed527c80b5b9536ddf1ecb732f1c2f2e18fdaa32cfc5ed570c631c6e250bdf0e` | equivalent | true | pass | pass |
| `runtime-pie` | static-pie | 325,472 | `032f049513fbcd71484598031fdf8e4dd9d190804dd66975063af9e3bb10b39d` | 329,632 | `03f4bdd8168fc84d7d3b69580e5e5a5c5ae211985b969fbb08d12f7e118c15a4` | known-tables(3) | true | pass | pass |
| `runtime-exec` | static-et-exec | 313,128 | `9cad973857aefb41f1d8df0f9210f6298fed30e4ef324e6ed42a427d0757144d` | 316,088 | `c2382f9a25cca143145c44b3dfbef760ebd1df6bcb5fc7f1834a9a289fd7dc2a` | equivalent | true | pass | pass |
| `constructors-pie` | static-pie | 306,384 | `feed113387b32b2566e8522468ebd8a60362f991293506e78788474178a4a2f1` | 310,312 | `f237bdab6c0062435625f62c21d51600c622058373fde8afb5ce27e6c7eaaadc` | known-tables(3) | true | pass | pass |
| `constructors-exec` | static-et-exec | 293,976 | `f4a17124acc7266f18f11515859eaf0b472fa828abf2cf7c087c6b81f6401572` | 296,832 | `3c4e83c6b219b2a06c0f3b7a478f7ee1617a84568de469c3acfe35bb45395b0e` | equivalent | true | pass | pass |
| `threads-pie` | static-pie | 317,136 | `a3f6d5dbc428bf5a3ca881efeccf75f95acbb63b01c979d24bdc1e77db076832` | 321,096 | `1208dd603e582b6c8f5599db380b1aceb56e09a58949ec58ec491bb11a59156e` | known-tables(3) | true | pass | pass |
| `threads-exec` | static-et-exec | 304,792 | `82957af202439ed22ac707876e8a89cfc7b7d5ab488df54d6574ef168882dd8a` | 307,744 | `f068c30ee676291c6a9058087b3dc028d46eade01949dbce5daa346157a50aa5` | equivalent | true | pass | pass |
| `multi-pie` | static-pie | 303,328 | `42b1f0a3f3edfe50a391cebc46ceb643ff47dbfa42f50721db2b453608ad10b7` | 307,256 | `f3c850a83b70e1c0d07a318bf6b61550d42d00d235ba9d967db4c5805a5c7c9e` | known-tables(3) | true | pass | pass |
| `multi-exec` | static-et-exec | 291,120 | `b5425a1a0e67a7de4095101f623f8d080360e3ebc7ed2f9c96ec141ee865398d` | 293,896 | `74e5e0a79e8f46b35b690e589b2f80cf90a62a663d1a6d8d9c489eec5b2d20ce` | equivalent | true | pass | pass |

xld is 3,920-4,160 B smaller than mold on static PIE (-1.23% to -1.28%) and 2,776-2,960 B smaller on static Executable (-0.94% to -0.96%): the omitted empty tables. On aarch64 all ten cases also pass: xld is 256-720 B smaller than mold (-0.08% to -0.21%), with the same `known-tables(3)` static-PIE lines and `equivalent` static Executables. `compare.xsh` reports exactly three lines on static PIE (`.hash`, `.gnu.hash`, `.dynsym`; these static-PIE outputs have no differing `.dynstr`) and no line on static Executable.

### aarch64 (sentry ctrs native arm64 lab, gcc 15.2.0)

`DOCKER_CONTEXT=ctrs sh dev/crabc.sh` at `6321137`:

`# crabc-static	target=aarch64-unknown-linux-musl	revision=6321137df3a43a7b4f45b9ce6b242744eedb0903	xsh=xsh 0.0.1 (07c42cdadc5a6ecb4aacf157fa3355d5ab8137fb)	gcc=gcc (Alpine 15.2.0) 15.2.0	archive_sha256=c3aee4fa92a7c41d6ff844d2c5fcdf6f07d176627a54e227dfbc3bad225ac6a9	archive_size=1997368	receipt_sha256=8373423bf48fdd9b471edd02536a77c282cec5b5a1940c8070f12f192b9b0769	manifest_sha256=c90baf4ab2955c3fe14414a3cd81a5688e47214e4a000474210284ddc42687f8	libc_sha256=5d9b0604e4603abb56c94e0876ba69dfd9383994ec5424c8fad86a6a3500a386	libc_members=1733	crt1_sha256=23240bb6b6ec48645d7b7137dea4e52ccd41c4275fbce1cb13439b04e740027b	rcrt1_sha256=d6b44fba4ff67e18ccc3310080308a7d09ddb2e128512956a95408b4d91e6a86	crti_sha256=b0049b4911f5f9acf26d7a48ca583b5994263e20a73129d33c37be6036594ddf	crtn_sha256=bb623e31762f8400a5fcee976978535c3b267d71978f8009bff8bc65eadf16e5	builtins_sha256=aaa735b2bcafeb0647b45c21b4bbb0dce17a1b5b02ae11d0391d6982d355e2a3	unwind_sha256=ab097cacf5c8a1f687637354ab5ddd4fe7669eb9e686bfdfb4ba9e95ba91548f	cases_sha256=89f8dd66fb6f206d2a6039a5a4a0577ede328e5c771ec7e8f8f9de3410487e65`

| case | mode | xld bytes | xld SHA-256 | mold bytes | mold SHA-256 | compare | det | verify | behavior |
|---|---|---|---|---|---|---|---|---|---|
| `hello-pie` | static-pie | 344,056 | `68833503deb9024f431fbd520e62da33c7b5aefcb44948233e356351d46d75e8` | 344,720 | `f0987f81cc999fc7e9e0b04e68d9a1d2c2fc740cbe5c26895a5adf757e3919ba` | known-tables(3) | true | pass | pass |
| `hello-exec` | static-et-exec | 333,432 | `3b8dc24c5f282ee705585b20646d667cd87129de04654256ee8accd69e54a416` | 333,784 | `8c9c60fe0215d67ab3d39ba3d6fd962ecf93e401f826433fe4470acf949b9103` | equivalent | true | pass | pass |
| `runtime-pie` | static-pie | 354,664 | `e8de95322fd4077a596baa67097d8c21c788ff345ce39d0aa539f0883f41fa4f` | 355,248 | `9cc4246999c9719b693aae6fc6f02d7282e3c9a9e85944241e5123865238477e` | known-tables(3) | true | pass | pass |
| `runtime-exec` | static-et-exec | 344,040 | `c177c93345a2912cbbfb3bec2f89fd095699e0add9c5c7584acaf4f013502b72` | 344,312 | `841d5fb1e8dfcdfc618d2b24a6ed6375f209524dc3d50838213c5989fd42d0a4` | equivalent | true | pass | pass |
| `constructors-pie` | static-pie | 348,984 | `0c61f20271f211c010f6abbceb7ad481f179ccb888b7014f98b39e0364c6f5ed` | 349,704 | `96c1c4a9b0ec4b18b1b9ae589210cbcc52131ecf548faee86a7790f0e672394e` | known-tables(3) | true | pass | pass |
| `constructors-exec` | static-et-exec | 338,232 | `7fe6a51d5ffb2f17dd5266b0ca3e114bae4752639f624d2707e4553513aec84a` | 338,568 | `3ad1f54f07e6f52c02f6471b5fd4cdb51227f62a211470f23e3aa7ce0c8f5278` | equivalent | true | pass | pass |
| `threads-pie` | static-pie | 358,560 | `81434a86c92b04cd9e03a2818daa6d8deddec8f411ee0369bb4f86497e793ec0` | 359,280 | `b212a226ecb531ef84578c06968a13c3714ae6bdde42fa55181f91f2374c99c7` | known-tables(3) | true | pass | pass |
| `threads-exec` | static-et-exec | 347,936 | `23b9793e095f06bc2d83fc74ee072a0fb8e9756ded4fa09238dbe9b6e187082a` | 348,272 | `664065ed7de3085a5c99542caa4c096d1dce5939fc4010abbd165b88e3b609c3` | equivalent | true | pass | pass |
| `multi-pie` | static-pie | 344,960 | `28bed7bc4c537b03cbac4a14b3c9aabb33198781aae06f243cbb739fb9d33d96` | 345,664 | `378c05d513ca75a9802099341826715f86f65f8dc647b309d72ed0b641df443f` | known-tables(3) | true | pass | pass |
| `multi-exec` | static-et-exec | 334,336 | `d49e071979e3c57f1c2209f02fc6572ebc37c40203cf92ca2f6d98f43e63c965` | 334,592 | `33cc1297dfeae07554f46830f0b0e457f1f1e9b096c909a0c450e32f14d9b67c` | equivalent | true | pass | pass |

## Known differences vs mold (static PIE only)

For static PIE outputs `compare.xsh` reports exactly the three mold-only empty tables `.hash`,
`.gnu.hash` and `.dynsym` (`known-tables(3)`); the suite's allowlist also admits `.dynstr`, which
the Buildlib `xsht-crabc` link showed (three or four lines, never anything else). Both linkers
build `.rela.dyn` and RELRO as `verify.xsh` requires. Static Executables compare as equivalent
semantics with no line. xld's outputs are smaller than mold's on every fixture in both cells
(256-720 B on aarch64, 2,776-4,160 B on x86_64; the omitted tables); see the receipt rows.

## What stays open

- Acceptance is the coordinator's: `crabc-static` is `landed` in `conformance/units.tsv` with
  the check `sh dev/crabc.sh`; both native runs are recorded above, and the coordinator accepts
  after reviewing them (`make score`/`make controls` are unaffected by this unit).
- `crabc-dynamic` remains blocked on crabc's own loader/CRT qualification (see `docs/roadmap.md`
  and `conformance/briefs.md`).
- No LTO, no C++/Rust std fixtures here — this cell is the static sysroot's C link surface (the
  Buildlib experiment already linked the complete Rust XSH runtime and Rust consumers against
  the same pinned sysroot; those receipts stay in `evaluation/buildlib/README.md`).
