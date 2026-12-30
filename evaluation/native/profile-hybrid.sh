#!/bin/sh
# Profile of the hybrid-compiled xld linker on the x86_64 runtime fixture with the XSH runtime
# profiler: `xsht profile --hybrid` (XSH-738, XSH master >= release-7c7137dd1) builds the
# translator and a native-program under the profiling profile, packages `src/main.xsh`, runs the
# link under the sampler and writes the unified `xsht-profile/1` JSON report: per-function
# samples and stacks, allocations (count/bytes/live/peak), copy-on-write events, boundary
# calls/sites and the linker's own `XLD_TIMING` phases.
# The GDB/Python stop-sampler (`evaluation/native/sample-hybrid.sh`, `sample.py`) stays the
# independent validation oracle (evaluation/native/README.md, "Hybrid self-profile validation").
# Usage: profile-hybrid.sh NAME
# Environment:
#   XLD_LANE          native lane directory (default /home/josh/repos/laputa-systems/xld/.work/tmp/native-lane)
#   XLD_PROFILE_LAB   xld-lab image whose /opt/xsh/xsht is the pinned xsht with `profile`
#                     (default: the lab image tag this checkout's tools.toml builds, as dev/lab.sh does;
#                     extract it to the output directory)
#   XLD_PROFILE_IMAGE xsh-test image with cargo, rustc and rust-src for the native build
#                     (default xsh-test:3d56101fa395572f)
#   XSH_SOURCE        XSH checkout at the pinned release or newer (default $XLD_LANE/xsh-profile/xsh)
#   XLD_PROFILE_CACHE cargo target directory reused across runs (default $XLD_LANE/xsh-profile-target)
#   XLD_PROFILE_HZ    sampler rate (default 100)
# Runs on the Linux lab host; results in $XLD_LANE/logs/profile-NAME/{profile.json,profile.out,
# profile.err,timing.tsv,rc.txt,summary.txt}. The first run builds the debug native-lex and the
# profiling native-program into XLD_PROFILE_CACHE (several minutes); later runs reuse the
# dependency cache but `xsht profile` rebuilds the native-program crate each time (~2 min, the
# package is a new temporary directory).
set -u
L=${XLD_LANE:-/home/josh/repos/laputa-systems/xld/.work/tmp/native-lane}
NAME=${1:?usage: profile-hybrid.sh NAME}
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
if [ -z "${XLD_PROFILE_LAB:-}" ]; then
    if [ -f "$ROOT/dev/pins.sh" ] && [ -f "$ROOT/tools.toml" ]; then
        . "$ROOT/dev/pins.sh"
        KEY=$(mktemp "${TMPDIR:-/tmp}/lab-key.XXXXXX")
        { cat "$ROOT/dev/lab/Dockerfile" "$ROOT/tools.toml"; echo "$DONOR_COMMIT"; } > "$KEY"
        LAB=xld-lab:$(digest "$KEY" | cut -c1-16)
        rm -f "$KEY"
    else
        echo "profile: set XLD_PROFILE_LAB to an xld-lab image with the pinned xsht" >&2; exit 2
    fi
fi
LAB=${XLD_PROFILE_LAB:-$LAB}
IMAGE=${XLD_PROFILE_IMAGE:-xsh-test:3d56101fa395572f}
XSH=${XSH_SOURCE:-$L/xsh-profile/xsh}
CACHE=${XLD_PROFILE_CACHE:-$L/xsh-profile-target}
HZ=${XLD_PROFILE_HZ:-100}
OUT="$L/logs/profile-$NAME"
mkdir -p "$OUT" "$CACHE"
[ -f "$XSH/experiments/native-lex/main.rs" ] || { echo "profile: XSH_SOURCE=$XSH is not an XSH checkout (set XSH_SOURCE)" >&2; exit 2; }
if [ ! -x "$OUT/xsht" ]; then
    docker run --rm --network none -v "$OUT:/out" "$LAB" sh -c 'cp /opt/xsh/xsht /out/xsht && chmod 755 /out/xsht' > /dev/null 2>&1 || { echo "profile: cannot extract xsht from $LAB" >&2; exit 2; }
fi
if [ ! -d "$OUT/sysroot/x86_64/usr/lib" ]; then
    mkdir -p "$OUT/sysroot"
    docker run --rm --network none "$LAB" tar -C /opt/sysroot -cf - . | tar -C "$OUT/sysroot" -xf -
fi
REV=$(git -C "$XSH" rev-parse HEAD 2>/dev/null || echo unknown)
cat > "$OUT/inside.sh" <<'EOF'
#!/bin/sh
# Runs inside the profile image: builds the fixture link argv, then runs the link under
# `xsht profile --hybrid`, which builds and samples the native program and writes the report.
set -u
mkdir -p /tmp/o
rm -rf /tmp/o
cp -r /objects /tmp/o
args=""
for n in $(awk -F '\t' '$1 == "obj" {print $2}' /xld/dev/runtime-fixture/inputs.x86_64.tsv); do args="$args /tmp/o/$n"; done
S=/opt/sysroot/x86_64
set -- -m elf_x86_64 -static -e _start --gc-sections -z norelro --defsym=__isoc23_sscanf=sscanf --defsym=__isoc23_strtol=strtol $S/usr/lib/crt1.o $S/usr/lib/crti.o $args --start-group $S/usr/lib/libc.a $S/gcc/libgcc.a --end-group $S/usr/lib/crtn.o -o /out/out.a
printf '%s\n' "$@" > /out/argv.txt
cd /tmp
XLD_TIMING=/out/timing.tsv XSH_PROFILE_RATE_HZ="$HZ" /xsht profile --hybrid --json /out/profile.json /xld/src/main.xsh -- "$@" > /out/profile.out 2> /out/profile.err
echo "rc=$?" > /out/rc.txt
EOF
chmod 755 "$OUT/inside.sh"
docker run --rm --pids-limit 4096 --memory 16g --security-opt no-new-privileges \
  -v "$XSH:/xsh" -v "$CACHE:/target" -v "$L/xld:/xld:ro" -v "$OUT/xsht:/xsht:ro" \
  -v "$L/xld/.work/tmp/runtime-fixture/objects-x86_64:/objects:ro" \
  -v "$OUT:/out" -v "$OUT/sysroot:/opt/sysroot:ro" \
  -e XSH_SOURCE_ROOT=/xsh -e CARGO_TARGET_DIR=/target \
  -e XSH_CODEGEN=llvm -e XSH_LIBC=musl -e XSH_SOURCE_REVISION="$REV" \
  -e HZ="$HZ" \
  "$IMAGE" sh /out/inside.sh > "$OUT/docker.log" 2>&1 || true
{
  echo "== $NAME $(date -u +%H:%M:%S)"
  echo "-- rc $(cat "$OUT/rc.txt" 2>/dev/null)"
  echo "-- timing"
  cat "$OUT/timing.tsv" 2>/dev/null
  echo "-- profile"
  cat "$OUT/profile.out" 2>/dev/null
} > "$OUT/summary.txt"
cut -c1-200 "$OUT/summary.txt"
