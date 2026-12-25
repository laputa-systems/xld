#!/bin/sh
# In the lab: writes or checks the digests of the tools that judge a link, in conformance/lab/MACHINE.sha256.
set -eu

lock=/xld/conformance/lab/$(uname -m).sha256
tools="/opt/donor/mold /opt/xsh/xsh /opt/xsh/xsht /opt/sysroot/aarch64/usr/lib/libc.a /opt/sysroot/x86_64/usr/lib/libc.a"
for name in as clang g++ gcc gdb ld ld.lld llvm-nm llvm-objdump llvm-readelf objcopy objdump qemu-aarch64 qemu-x86_64 readelf; do
    path=$(command -v "$name")
    path=$(readlink -f "$path")
    tools="$tools $path"
done
mkdir -p /xld/conformance/lab
case "$1" in
    # shellcheck disable=SC2086
    write) sha256sum $tools | sort -u -k 2 >"$lock" ;;
    check) sha256sum -c "$lock" >/dev/null || { echo "lab: tools differ from $lock; results do not count until the coordinator refreezes" >&2; exit 1; } ;;
    *) echo "usage: tools.sh write|check" >&2; exit 2 ;;
esac
