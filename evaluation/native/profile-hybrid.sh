#!/bin/sh
# Profile of the hybrid-compiled xld linker on the x86_64 runtime fixture:
#   - timed run with XLD_TIMING (PHASE lines: monotonic ns, CPU ticks, RSS) and
#     XSH_NATIVE_BOUNDARY_STATS=1 (interpreter<->native boundary counters)
#   - optional gdb stack samples of the running link (no perf in the image; perf_event_paranoid=2)
# The GDB/Python stop-sampler is the independent validation oracle while runtime profiling is
# XSH's to own: `xsht profile` (XSH-738) will cover interpreted, native and hybrid execution in
# one unified report (per-function CPU and stacks, allocations, clone/COW events, boundary
# costs, XSH source attribution). When it lands, switch this script to `xsht profile` and
# re-take the profile attribution (evaluation/native/README.md, "Hybrid self-profile").
# Usage: profile-hybrid.sh BINARY NAME [gdb_samples]
# Runs on the Linux lab host; XLD_LANE defaults to the native lane directory.
# Results: $XLD_LANE/logs/profile-NAME/{timing.tsv,run.stderr,summary.txt}
set -u
L=${XLD_LANE:-/home/josh/repos/laputa-systems/xld/.work/tmp/native-lane}
BIN=${1:?usage: profile-hybrid.sh BINARY NAME [samples]}
NAME=${2:?usage: profile-hybrid.sh BINARY NAME [samples]}
LAB=${XLD_PROFILE_LAB:-xld-lab:ba1bb90d79832760}
OUT="$L/logs/profile-$NAME"
mkdir -p "$OUT"
rm -rf "$L/xld/.work/tmp/hybrid-profile"
mkdir -p "$L/xld/.work/tmp/hybrid-profile"
cp "$L/bin/native-tools/$BIN" "$L/xld/.work/tmp/hybrid-profile/xld-native"
chmod 755 "$L/xld/.work/tmp/hybrid-profile/xld-native"
cat > "$OUT/inside.sh" <<'EOF'
#!/bin/sh
# Runs inside the lab image: builds the fixture link argv, runs the native linker with timing and
# boundary stats on, then prints the result files.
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
XLD_TIMING=/out/timing.tsv XSH_NATIVE_BOUNDARY_STATS=1 /usr/bin/time -v /xld/.work/tmp/hybrid-profile/xld-native "$@" > /out/run.stdout 2> /out/run.stderr
echo "rc=$?" > /out/rc.txt
EOF
chmod 755 "$OUT/inside.sh"
docker run --rm --network none --pids-limit 4096 --memory 16g --security-opt no-new-privileges \
  -v "$L/xld:/xld" -v "$L/xld/.work/tmp/runtime-fixture/objects-x86_64:/objects:ro" -v "$OUT:/out" \
  $LAB sh /out/inside.sh > "$OUT/docker.log" 2>&1 || true
{
  echo "== $NAME $(date -u +%H:%M:%S)"
  echo "-- rc $(cat "$OUT/rc.txt" 2>/dev/null)"
  echo "-- time"
  grep -E 'Elapsed|User time|System time|Maximum resident' "$OUT/run.stderr" 2>/dev/null
  echo "-- boundary"
  grep -h 'xsh-native-boundary' "$OUT/run.stderr" 2>/dev/null | head -3
  echo "-- timing"
  cat "$OUT/timing.tsv" 2>/dev/null
} > "$OUT/summary.txt"
cut -c1-200 "$OUT/summary.txt"
