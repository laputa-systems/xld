#!/bin/sh
# Function-level sample of the hybrid-compiled xld linker on the x86_64 runtime fixture:
# gdb runs the binary under its Python sampler (sample.py: timer SIGINT + thread apply all bt),
# writing stops to $XLD_LANE/logs/sample-NAME/samples.txt. ptrace_scope=1 forbids attaching, so the
# target is a child of gdb.
# The GDB/Python stop-sampler is the independent validation oracle while runtime profiling is
# XSH's to own: `xsht profile` (XSH-738) will cover interpreted, native and hybrid execution in
# one unified report. When it lands, switch profile-hybrid.sh/sample-hybrid.sh to `xsht profile`
# and re-take the profile attribution (evaluation/native/README.md, "Hybrid self-profile").
# Usage: sample-hybrid.sh BINARY NAME [interval_s]   (run on the Linux lab host)
set -u
L=${XLD_LANE:-/home/josh/repos/laputa-systems/xld/.work/tmp/native-lane}
BIN=${1:?usage: sample-hybrid.sh BINARY NAME [interval]}
NAME=${2:?usage: sample-hybrid.sh BINARY NAME [interval]}
INTERVAL=${3:-0.12}
LAB=${XLD_PROFILE_LAB:-xld-lab:ba1bb90d79832760}
OUT="$L/logs/sample-$NAME"
mkdir -p "$OUT"
cp "$L/bin/native-tools/$BIN" "$OUT/xld-native"
cp "$(dirname "$0")/sample.py" "$OUT/sample.py"
chmod 755 "$OUT/xld-native"
cat > "$OUT/inside.sh" <<'EOF'
#!/bin/sh
set -u
mkdir -p /tmp/o
rm -rf /tmp/o
cp -r /objects /tmp/o
args=""
for n in $(awk -F '\t' '$1 == "obj" {print $2}' /xld/dev/runtime-fixture/inputs.x86_64.tsv); do args="$args /tmp/o/$n"; done
S=/opt/sysroot/x86_64
exec gdb -q -batch -x /out/sample.py --args /out/xld-native -m elf_x86_64 -static -e _start --gc-sections -z norelro --defsym=__isoc23_sscanf=sscanf --defsym=__isoc23_strtol=strtol $S/usr/lib/crt1.o $S/usr/lib/crti.o $args --start-group $S/usr/lib/libc.a $S/gcc/libgcc.a --end-group $S/usr/lib/crtn.o -o /out/out.a
EOF
chmod 755 "$OUT/inside.sh"
docker run --rm --network none --pids-limit 4096 --memory 16g --security-opt no-new-privileges \
  -v "$L/xld:/xld" -v "$L/xld/.work/tmp/runtime-fixture/objects-x86_64:/objects:ro" -v "$OUT:/out" \
  -e SAMPLE_OUT=/out/samples.txt -e SAMPLE_INTERVAL="$INTERVAL" \
  $LAB sh /out/inside.sh > "$OUT/docker.log" 2>&1 || true
grep -h '^#' "$OUT/samples.txt" 2>/dev/null | awk '{print $2}' | sort | uniq -c | sort -n | tail -25
echo "stops: $(grep -c '===SAMPLE===' "$OUT/samples.txt" 2>/dev/null)"
