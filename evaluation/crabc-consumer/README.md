# Crabc consumer qualification: opt-in xld provider on the XSH and XTTY workloads (XLD-17)

This directory records the receipts for [XLD-17](../../work/tickets/XLD-17.json): the Buildlib
opt-in xld provider (`crabc_cargo --xld NAME`) exercised on the XSH Crabc workload (`xsh` and
`xsht`) and the XTTY Crabc workload (`xtty`), dual-linked against mold on x86_64 and aarch64.
mold stays the production linker and the default everywhere (XLD-18): the provider's `--xld`
option is the only thing that selects xld, and the baseline runs here used the same
`crabc_cargo.xsh` command without `--xld`.

## Pins

| item | value |
|---|---|
| Buildlib | `912da8621bd37f0a205776050ab734cf2fa8cf02` (main; PR #230 merged) |
| xld source (provider input) | commit `1cc093b22328cd40841b71c44866d84d5b89a97f`; `xld-src-1cc093b.tar.xz` 749,776 B, SHA-256 `82e76c07ef4c8ea33823310f0a7e2e4cb1b156048c9ae6cc28e0f836c62c0690` (`git archive --format=tar 1cc093b \| xz -9`) |
| pinned XSH interpreter | release `752192c2733f0380790147aa02eeaa6665a4dbb3`; x86_64-linux-musl SHA-256 `f240c2dd24050eb665606ef7a941219e95a6ec46fd9b0fdc7bd9b6294b1cd009`, aarch64-linux-musl SHA-256 `12d860807ad0ae6e93c8faea6bfef065cf564c7f0541e8287f4387c0afbfc7e6` |
| rustc / cargo | 1.102.0-nightly (5b7b37aef 2026-11-08) / 1.102.0-nightly (c07ac2c4d 2026-11-06) |
| mold (both hosts and the arm64 image) | 3.1.0 (`546452484976e727f83d326bd576ef500108c30e`) |
| Crabc static sysroot | release `327afdb737b6a94250f425fbdef31f661ee2d1ff` (native-allocator cutover); x86_64 archive 2,092,676 B SHA-256 `1133cbf74664463cfbebbbffc0d2f90ffacaa9ab43ef9e3404f4f4b2b2a9aca9`, aarch64 archive 2,078,668 B SHA-256 `6cd17344b71e6e34472048b04c3e19869f44938108d00e59c8c73a120d9e9336`; `libc.a` digests `317d6633d6bd6430802e780bca3c4d570e86cfb66f76402a6cd75ef375b05353` (x86_64, 1,917 members) and `fddb341bafad8ad9f4d1c5a3e24c703f657ab02bbfc3cadae1cb991cdca96f05` (aarch64, 1,959 members) |
| XSH source | `263b650f35695adc6ef23760a095522f28f6337a` (PR #1985, `build/crabc-lock-327afdb`: `dev/crabc.lock` bumped to Crabc `327afdb7`) |
| XTTY source | `c56101fdc6bbaf421ad9af29b9095aa420e48c52` (PR #20, `build/crabc-native-allocator`: Crabc `327afdb7` and its closure check) |
| XTTY engine | Ghostty `4bb87ecb60342b79afe5a6b8ef83e6fbb2f0fb2c` built with Zig 0.17.1 (`scripts/engine.sh`, `-Doptimize=ReleaseSafe -Dcpu=baseline`) |

Hosts: x86_64 on threadripper (native Alpine x86_64, 32 CPUs, host load1 ~25-30 from other
lanes); aarch64 on sentry's native arm64 containers (`DOCKER_CONTEXT=ctrs`, `xsh-test` image id
`b95d844cc19c`, `3d56101fa395572f` tag on threadripper; sentry load1 ~24-30). The aarch64
lines were produced with `docker run` in one container at a time.

The provider input lock used for both workloads is [`sources.lock.json`](sources.lock.json): it
pins the two Crabc static archives by target, size and SHA-256, and the xld source archive by
full commit in `version`, size and SHA-256 with no target. The xld entry's URL is the intended
release path (`releases/download/xld-src-1cc093b/xld-src-1cc093b.tar.xz`); no xld release asset
is published yet, so the cache directory was pre-seeded with the exact archive produced by the
`git archive` command above and Buildlib verified its pinned size and SHA-256 before use. A
clean cache needs that archive published at the URL (or a local mirror; Buildlib only accepts
`https://` URLs in a lock).

Old Crabc `9e3b3d6c` (still on XSH master and XTTY main at the time of this run) is refused by
Buildlib's `crabc_cargo --binary` with `links GCC-built objects: GCC: (Alpine 15.2.0) 15.2.0`:
its `libc.a` member `mimalloc-v3.5.0-static.o` carries a GCC `.comment`. The new native-allocator
release `327afdb7` has no such member and passes the check on both architectures. XSH PR #1985
and XTTY PR #20 carry the matching `dev/crabc.lock` / `scripts/build-crabc.sh` pins; neither was
merged by this lane.

## Invocation

The provider is the Buildlib checkout's `src/buildlib/xsh/crabc_cargo.xsh` run under the pinned
XSH release binary (the installed-modules layout of Buildlib is not needed when the whole
source tree is used; `module.path()` finds `crabc_ld.xsh` next to `crabc_cargo.xsh`):

```sh
XSH .../buildlib/src/buildlib/xsh/crabc_cargo.xsh -- -- \
  --lock sources.lock.json --target <triple> --cache <cache> --target-dir <dir> \
  --binary <binary> [--xld xld-src-1cc093b.tar.xz] -- <cargo args...>
```

The extra `--` is needed with the XSH `cli.parse` of the pinned release: `xsh .../crabc_cargo.xsh
-- --lock ...` rejects `--lock` as `unknown argument at argv[0]`; `-- -- --lock ...` passes it
through (Buildlib's `src/buildlib/xsh/crabc_test.xsh` uses the two-`--` form; the example in
`docs/tools.md` shows only one and fails as written on this interpreter). This is a Buildlib
docs defect, not filed here.

With `--xld NAME` the provider extracts the xld source archive under
`<target-dir>/crabc/xld-<archive-sha256>`, writes a wrapper
`<sysroot-parent>/static-xld-1cc093b22328-linker` that runs the xld entry
`<xld-root>/src/main.xsh` under the pinned XSH with no PATH entry or global symlink, and passes
the wrapper to Cargo as target linker. `crabc_ld.xsh` then plans the Crabc static PIE link
(`dev/crabc-linker.sh`'s input classification in XSH module form) and writes the trace beside
the output with the header
`linker: xld 1cc093b22328cd40841b71c44866d84d5b89a97f sha256=82e76c... xsh=<xsh-sha256>`.
Without `--xld` the same wrapper path `static-linker` runs `mold` under the same XSH and the
trace has no header; `crabc.static_link` records the header in the receipt's additive `linker`
field (null for mold). The XSH source `/dev/crabc-linker.sh` and XTTY scripts were not modified
and remain on mold.

## XSH Crabc workload

Built the verification-profile Linux products from XSH `263b650f` with the XSH Crabc recipe:
`cargo build --locked --profile verification -Z build-std=std -Z build-std-features=optimize_for_size
--target <triple> -p xsh --no-default-features --features "xsh/net xsh/ssh xsh/tools xsh/allocator-bun" --bin xsh`
and the same for `-p xsht --no-default-features --features "xsht/native-tests,xsht/allocator-bun" --bin xsht`,
with `XSH_LIBC=crabc`, `XSH_CRABC=<provider product root>`, `XSH_CRABC_COMMIT=327afdb7...`,
`XSH_CRABC_SYSROOT_SHA256=<archive sha256>`, `XSH_SOURCE_REVISION=263b650f...`,
`CC_<triple>=dev/crabc-cc.sh`, the distribution CFLAGS (`-march=x86-64-v3
-fno-asynchronous-unwind-tables -fno-unwind-tables` on x86_64; `-march=armv8-a+crypto
-fno-asynchronous-unwind-tables -fno-unwind-tables` on aarch64) and the distribution rustflags
(`-Zlocation-detail=none -Zunstable-options -Cpanic=immediate-abort -C target-cpu=... -C
force-unwind-tables=no -C target-feature=+crt-static -C link-arg=--defsym=__isoc23_sscanf=sscanf
-C link-arg=--defsym=__isoc23_strtol=strtol -C link-arg=--build-id=sha1
-C link-arg=--icf=safe`); the provider adds `--cfg=rustix_use_libc -C target-feature=+crt-static
-C link-self-contained=no` (and `-C link-arg=-static-pie` on aarch64) and prepends `--sysroot` to
CFLAGS. Each package was built once without `--xld` (mold baseline) and once with `--xld
xld-src-1cc093b.tar.xz`, with `--binary` for the provider receipt.

### x86_64

| product | linker | bytes | SHA-256 | receipt |
|---|---|---:|---|---|
| `xsh` | mold 3.1.0 | 44,122,136 | `7aa5f00d46e94d0a5419da6252c75c532d71dfebca10319e046885f2d6941620` | `linker: null`; trace `ff4dd6f3e617eadf151a6e14c0c74548ee8bee394b527fefdce34224606d7875` (5,899 input lines, 297 files, 5,830 archive members, 124,979,682 B) |
| `xsh` | xld `1cc093b2` interpreted | 43,050,208 | `6c602e773238760040935055ad2da5c5dbb8e791c70ef6c4f4b24f291ba69800` | `linker: {name: xld, revision: 1cc093b2, sha256: 82e76c…, xsh_sha256: f240c2dd…}`; trace `ea10fb8ff5df481221e9cd0c87d95fcdfa7178421c41e5e7a8efbe55be82e73c` (same 5,899 lines / 297 files / 5,830 members / 124,979,682 B plus header) |
| `xsht` | mold 3.1.0 | 50,395,880 | `00cc3477acae39c55e8ce6d5d254eb2f841d8d61bf3230e0955f1bb23e4b892f` | `linker: null`; trace `8d6f6e3e0e27b8918f9462ffd38bcd4d6625ffc73018488ba834d9c5549104a8` (5,892 input lines, 248 files, 5,873 archive members, 141,902,282 B) |
| `xsht` | xld `1cc093b2` interpreted | 49,198,184 | `919112a5aaa87266065b6c34cbb00f1e37881c4f7f084454f7d336ac481f9b27` | `linker: {name: xld, revision: 1cc093b2, sha256: 82e76c…, xsh_sha256: f240c2dd…}`; trace `504b95f3218bec64ac1ba167cb27cef3b0da3de7a76e60359554853c597e8d62` (same 5,892 lines / 248 files / 5,873 members / 141,902,282 B plus header) |

`xsh` xld is 1,071,928 B smaller than mold (-2.43%), `xsht` xld 1,197,696 B smaller (-2.38%). The
xld traces' ordered input lists equal mold's except that rustc's temporary `symbols.o` directory
name differs between the two builds (`xsh`: `out/rustcg5UvIH/symbols.o` vs
`out/rustc8B4nXj/symbols.o`; `xsht`: `out/rustcPcsoMm/symbols.o` vs `out/rustcL6hrf7/symbols.o`);
all other lines and the file/member/byte totals match. Both `verify.xsh` exit 0 on all four
outputs. `compare.xsh` (x86_64) exits 1 with exactly five lines for both products: `reference`
and `candidate` undefined strong symbol `__tls_get_addr` (the linker relaxed the local-dynamic
TLS sequences in both builds; Crabc's `libc.a` does not define it), and `.hash`, `.gnu.hash`,
`.dynsym` missing in the candidate (mold's empty static-PIE tables). readelf deltas (mold → xld):
for `xsh`, program headers 11 → 11, sections 36 → 32, entry `0x2cab70` → `0x2d08b0`, `.text`
0x1d27a08 → 0x1d27948 (-192 B), `.rodata` 0x20effa, `.data` 0xd3a8, `.bss` 0x82a7f0,
`.rela.dyn` 0x89a00 unchanged, `.dynamic` 0x180 → 0x110, `.got` 0xbe00 → 0xbdf8,
`.relro_padding` 0xe00 → 0x210, `.symtab` 0x1679d0 → 0x143460, `.strtab` 0x846591 → 0x75f4ea;
for `xsht`, program headers 11 → 11, sections 36 → 32, entry `0x3a79b0` → `0x3a98f0`, `.text`
0x20a6188 → 0x20a60c8 (-192 B), `.rodata` 0x2abd3a, `.data` 0xd448, `.bss` 0x82b3f0,
`.rela.dyn` 0xbf8c8 unchanged, `.dynamic` 0x180 → 0x110, `.got` 0xcad0 → 0xcac8,
`.relro_padding` 0xab0 → 0xcc0, `.symtab` 0x1996f8 → 0x172b30, `.strtab` 0x995f1d → 0x896783.
`.dynamic` flags are `BIND_NOW STATIC_TLS` (mold) vs `BIND_NOW` (xld), `FLAGS_1 NOW PIE` both.
Behavior: `--version` and `--build-info` are byte-identical for both products (`xsh 0.0.1
(263b650f35695adc6ef23760a095522f28f6337a) crabc 327afdb737b6a94250f425fbdef31f661ee2d1ff
sysroot 1133cbf74664463cfbebbbffc0d2f90ffacaa9ab43ef9e3404f4f4b2b2a9aca9`, and the `xsht`
line); an `xsh` script exercising `print (1 + 2)`, `let n = 6 * 7; print $n`, and `if 1 < 2 {
print "yes" } else { print "no" }` exits 0 with identical stdout/stderr (`3`, `42`, `yes`), the
refusal of an invalid script is identical (`err[check.unresolved-proc-command]`, exit 2 on both),
and `xsht check`, `highlight`, `ast` and `--help` on a trivial script exit 0 with byte-identical
output.

### aarch64

| product | linker | bytes | SHA-256 | receipt |
|---|---|---:|---|---|
| `xsh` | mold 3.1.0 | 38,501,552 | `e76029e44a39e44ff3e959cff814eac31b229c73d30adfb0feed501af3af3d81` | `linker: null`; trace `d3501409c9305b8b49bc1ffae065d3b9edfc020605dd51294d8ca39dfbcc2a7c` (5,925 input lines, 296 files, 5,856 archive members) |
| `xsh` | xld `1cc093b2` interpreted | 37,974,864 | `3d162fa8c1e629d7514f228e69615d5330ee20d36e770c2e2e555c1a0fa0f80f` | `linker: {name: xld, revision: 1cc093b2, sha256: 82e76c…, xsh_sha256: 12d86080…}`; trace `ee6656cef672853c2dfb8bd8202a085a6399680dce0e6293ad1d431abb40f5a3` (same 5,925 lines / 296 files / 5,856 members plus header) |
| `xsht` | mold 3.1.0 | 44,231,728 | `ee172634a25234ec61a467aef47290079647565e1df054d7bcacfc684d2b2617` | `linker: null`; trace `30611aa77044605b337266b257580970883be2598e556f459c5aaa309737df23` (5,918 input lines, 247 files, 5,899 archive members) |
| `xsht` | xld `1cc093b2` interpreted | 43,614,592 | `37895cedecc4f3b01891cb58713799100ce3bc65d220ce06bb880157ffa55da6` | `linker: {name: xld, revision: 1cc093b2, sha256: 82e76c…, xsh_sha256: 12d86080…}`; trace `9e248a21407d5ea0662659d766ee6fbb1376d7f4b3ebb1962a12cd1270979107` (same 5,918 lines / 247 files / 5,899 members plus header) |

`xsh` xld is 526,688 B smaller than mold (-1.37%), `xsht` xld 617,136 B smaller (-1.40%). The
xld trace's ordered input list equals mold's except for rustc's temporary `symbols.o` directory
name (`xsh`: `out/rustcq3BzfS/symbols.o` vs `out/rustc62LMO2/symbols.o`; `xsht`:
`out/rustcTfYcOh/symbols.o` vs `out/rustcC7GjqT/symbols.o`). Both `verify.xsh` exit 0 on all
four outputs. `compare.xsh` (aarch64) exits 1 with only the three expected lines for both
products: `.hash`, `.gnu.hash` and `.dynsym` missing in the candidate (no `__tls_get_addr` line
on aarch64). readelf deltas (mold → xld): for `xsh`, program headers 11 → 11, sections 36 → 32,
entry `0x267fa8` → `0x269e08`, `.text` 0x17276c0 → 0x172749c (-548 B), `.rodata` 0x1c4302,
`.data` 0xd3a8, `.bss` 0x82a941 unchanged, `.rela.dyn` 0x66df8 → 0x67248, `.dynamic` 0x180 →
0x110, `.got` 0x7f8 → 0x960, `.relro_padding` 0x5988 → 0x3c68, `.symtab` 0x2f1870 → 0x2efe00,
`.strtab` 0x7ddf16 → 0x75d3be; for `xsht`, program headers 11 → 11, sections 36 → 32, entry
`0x337348` → `0x338718`, `.text` 0x19e5060 → 0x19e492c (-1,844 B), `.rodata` 0x25a782, `.data`
0xd3c8, `.bss` 0x82b541 unchanged, `.rela.dyn` 0x9ad28 → 0x9b1f0, `.dynamic` 0x180 → 0x110,
`.got` 0x7e8 → 0x978, `.relro_padding` 0xa658 → 0x98b0, `.symtab` 0x374178 → 0x372930, `.strtab`
0x9271ef → 0x89131c. `.dynamic` flags are `BIND_NOW STATIC_TLS` (mold) vs `BIND_NOW` (xld),
`FLAGS_1 NOW PIE` both. Behavior inside the arm64 container: `--version` and `--build-info`
byte-identical for both products (`xsh 0.0.1 (263b650f35695adc6ef23760a095522f28f6337a) crabc
327afdb737b6a94250f425fbdef31f661ee2d1ff sysroot
6cd17344b71e6e34472048b04c3e19869f44938108d00e59c8c73a120d9e9336`, and the `xsht` line);
the `xsh` script run prints `3`/`42`/`yes` with exit 0 on both, an invalid script is refused
identically (exit 2, same stderr), and `xsht check`/`highlight`/`ast`/`--help` exit 0 with
byte-identical output. An independent repeat of the xld `xsht` link produced the identical
`37895ced…` binary.

## XTTY Crabc workload

Built the release `xtty` binary from XTTY `c56101fd` with the pinned Zig 0.17.1 Ghostty engine
archive (`XTTY_ENGINE_DIR=.../4bb87ecb60342b79afe5a6b8ef83e6fbb2f0fb2c-<triple>`) through the
provider: `cargo build --locked --release --target <triple> -p xtty --bin xtty` with
`CC_<triple>=/usr/bin/clang-23` and CFLAGS `--target=<triple> -fno-asynchronous-unwind-tables
-fno-unwind-tables`; the provider adds the Crabc `--sysroot` to CFLAGS and the `--cfg=rustix_use_libc
-C target-feature=+crt-static -C link-self-contained=no` rustflags. This is the XTTY Crabc
workload's Rust product against Crabc `327afdb7` (the same engine archive, crate and sysroot as
`scripts/build-crabc.sh`), but it is not the script's exact link line: it uses the provider's
wrapper/xld path instead of `build-crabc.sh`'s `-fuse-ld=lld` and `-C link-arg=-Wl,-Map`, it does
not run the script's `objcopy --localize-symbol` of the panic handler, and it passes no
`-C metadata`/`-C relocation-model=pic`. `check-pie.sh` accepts both outputs.

XTTY builds against the toolchain's prebuilt standard library, so `--binary` is not applicable:
Buildlib's `crabc.static_link` admits only inputs under the target directory and Crabc's archives,
and the provider returned `unexpected static linker input:
.../lib/rustlib/<triple>/lib/libstd-<hash>.rlib(lib.rmeta)` when `--binary` was given (the
provider's own docs say `--binary` needs `-Z build-std`). A `-Z build-std=std
-Z build-std-features=optimize_for_size` build of xtty fails while building `std` with
`error[E0152]: duplicate lang item in crate core: sized` (two `core`s: the build-std target core
and the toolchain prebuilt core), on both x86_64 and aarch64, so the xtty runs omit `--binary`
and have no provider JSON receipt. The provider still writes the `linker:` trace header for the
xld link (the same `crabc_ld.xsh` code path). XTTY has no `--binary` receipt because of this
prebuilt-std boundary; the recorded receipts are the trace headers and the binary/comparison
digests below.

### x86_64

| product | linker | bytes | SHA-256 | trace |
|---|---|---:|---|---|
| `xtty` | mold 3.1.0 | 8,216,912 | `2e27b9ec5ac910c3981a1d24f459cb5826828d1bc6cc10f43c02e1cae6a15b33` | `229f5237d8387c08e83928552adf35cf4cbcfb285ca350021aed26c06ede6ff8` (2,139 input lines, 57 files, 2,133 members, 69,485,982 B) |
| `xtty` | xld `1cc093b2` interpreted | 8,085,640 | `e214cc6e6970fc280530a10ed5e0022ad1544c67f614f3e049c9ef60f24ea254` | `3f701d6f2ae378e97c98e1cd2571362c12847cc66936aad4bc2cccb76f7a508b` (2,139 lines, 57 files, 2,133 members, 69,485,982 B plus `linker: xld 1cc093b2... sha256=82e76c... xsh=f240c2dd...` header) |

xld is 131,272 B smaller than mold (-1.60%). The xld trace equals mold's ordered input list
except for rustc's temporary `symbols.o` directory name (`rustcooh3yO` vs `rustclfCIKE`). `verify.xsh` exit 0 on both; `check-pie.sh` exit 0
on both; `compare.xsh` exits 1 with the same five lines as `xsh` x86_64 (`__tls_get_addr`
undefined strong in reference and candidate, `.hash`/`.gnu.hash`/`.dynsym` missing in the
candidate). readelf deltas (mold → xld): program headers 10 → 10, sections 34 → 30, entry
`0x1ec230` → `0x1f00f0`, `.text` 0x438bb8, `.rodata` 0x135c6a, `.data` 0x65c0, `.bss` 0x4196f0,
`.rela.dyn` 0x36b58 unchanged, `.dynamic` 0x160 → 0xf0, `.got` 0x1e78 → 0x1e70, `.relro_padding`
0x9f8 → 0xbc8, `.symtab` 0x67008 → 0x62ee0, `.strtab` 0x115b2f → 0xf5e7a; `.dynamic` flags
`BIND_NOW STATIC_TLS` (mold) vs `BIND_NOW` (xld), `FLAGS_1 NOW PIE` both. Behaviour: `xtty
--version` prints `xtty 0.1.0` on both (byte-identical); a headless PTY run of
`xtty --headless frame.ppm /bin/sh scripts/test-crabc.sh child signal` exits 0, delivers
`SIGUSR1` (`signal` file `received` identical), and writes a byte-identical 4,800,017-byte PPM
frame on both linkers.

### aarch64

| product | linker | bytes | SHA-256 | trace |
|---|---|---:|---|---|
| `xtty` | mold 3.1.0 | 7,545,424 | `14cb002a7fcafa27aa186756df15f0d77a669d525a4194207a85a6e5567b0971` | `6ea81d6d8297620f83c3a25cab27cafafced1eb80253a54c037e5d1b4a9b913e` (2,181 input lines, 57 files, 2,175 members, 71,529,500 B) |
| `xtty` | xld `1cc093b2` interpreted | 7,517,424 | `6c24a416b02086d9ebeef8d6a072d505ec89176eb882f3e72edc5efbdfe4b2d8` | `70916af2b4803fb759f96636044a014adc05fa08185fae36bf1239e7b4dc96a8` (2,181 lines, 57 files, 2,175 members, 71,529,500 B plus `linker: xld 1cc093b2... sha256=82e76c... xsh=12d86080...` header) |

xld is 28,000 B smaller than mold (-0.37%). The xld trace equals mold's ordered input list
except for rustc's temporary `symbols.o` directory name (`rustcojL9ws` vs `rustca9p6KD`). `verify.xsh` exit 0 on both; `check-pie.sh` exit 0
on both; `compare.xsh` (aarch64) exits 1 with only `.hash`, `.gnu.hash`, `.dynsym` missing in
the candidate (no TLS-symbol line on aarch64). readelf deltas (mold → xld): program headers
10 → 10, sections 35 → 31, entry `0x1dd1b8` → `0x1e1768`, `.text` 0x398250 → 0x39824c (-4 B),
`.rodata` 0x11d992, `.data` 0x65b8, `.bss` 0x419880 unchanged, `.rela.dyn` 0x317e8 → 0x31950,
`.dynamic` 0x160 → 0xf0, `.got` 0x2e0 → 0x350, `.relro_padding` 0xdff8 → 0x9a60, `.symtab`
0x94038 → 0x974b8, `.strtab` 0x1051ba → 0xf6b58; `.dynamic` flags `BIND_NOW STATIC_TLS`
(mold) vs `BIND_NOW` (xld), `FLAGS_1 NOW PIE` both. Behaviour inside the arm64 container:
`xtty --version` byte-identical (`xtty 0.1.0`), headless PTY run exits 0 with the signal file
and the 4,800,017-byte PPM frame byte-identical to mold.

## Provider smoke and receipts

Before the workload runs the provider was exercised on a minimal Rust `build-std` program in the
same lock/cache (both architectures) to confirm the opt-in path and receipts end to end; its
JSON receipts (`linker` field with `xld` `1cc093b2`, archive sha and XSH sha) are
[`receipts/smoke.x86_64.xld.txt`](receipts/smoke.x86_64.xld.txt) and
[`receipts/smoke.aarch64.xld.txt`](receipts/smoke.aarch64.xld.txt). The XSH provider receipts
are in `receipts/*.crabc-link.json`; the `xld` ones carry the `linker` object, the mold ones
`linker: null`. The compressed linker traces are in `receipts/*.crabc-link-trace.xz` (the
`xld` traces start with the `linker:` header; mold traces do not).

## Findings and open items

- **No xld defect found.** xld `1cc093b2` accepted the provider's planned Crabc static PIE argv
  for `xsh`, `xsht` and `xtty` on both architectures without refusal or diagnostic; all outputs
  pass `verify.xsh` and the one comparison delta is the already-recorded static-PIE table
  omission (`.hash`, `.gnu.hash`, `.dynsym`) plus the TLS symbol line where x86_64 relaxes
  `__tls_get_addr`. Behavior matches mold on the built products.
- **XTTY has no `--binary` receipt** because it uses the prebuilt standard library and Buildlib
  requires `-Z build-std` for its receipt check; xtty's `-Z build-std` fails `E0152` duplicate
  `core` lang item on both arches. XSH builds with `-Z build-std` and does produce receipts.
  This is a coverage gap for the opt-in provider on prebuilt-std consumers (Buildlib/XTTY
  owners), recorded rather than worked around.
- **Crabc `9e3b3d6c` is refused by the provider's receipt check** (GCC-built
  `mimalloc-v3.5.0-static.o` in `libc.a`); the native-allocator `327afdb7` passes. The workload
  pins are the open XSH PR #1985 and XTTY PR #20 branches; neither was merged here.
- **xld source archive is not published as a release asset**; the lock names its intended
  release URL and the cache was pre-seeded with the verified `git archive` bytes. Publishing the
  archive (or a lock with a served URL) is needed before a clean cache can fetch it.

## Receipts index

- [`sources.lock.json`](sources.lock.json) — the provider lock used for both workloads
- `receipts/smoke.{x86_64,aarch64}.xld.txt` — provider JSON and trace header for the smoke program
- `receipts/*.crabc-link.json` — provider receipts for `xsh`/`xsht` (mold and xld)
- `receipts/*.crabc-link-trace.xz` — compressed linker traces (xld traces carry the `linker:` header)
