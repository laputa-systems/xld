#!/bin/sh
# In the lab: the verifier must accept a good image and reject each corrupted copy of it.
set -eu

work=$(mktemp -d /tmp/verify.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
MACHINE=x86_64 XLD_LINKER=donor EXEC=
export MACHINE XLD_LINKER EXEC
ln -s /xld/dev/lab/ld.sh ld
clang --target=x86_64-alpine-linux-musl -I /xld/tests/ladder -O1 -ffreestanding -fno-pic -fno-pie -c -o a.o -xc - <<'EOF'
#include "sys.h"
int data = 5; int zeros[4000];
int main(void) { return data + zeros[1]; }
EOF
./ld -static -o good a.o
xsh /xld/dev/lab/verify.xsh -- good || { echo "verify-controls: rejected a good image" >&2; exit 1; }

# header KIND FLAGS: file offset of the first program header with this type, and these flags unless FLAGS is "any".
header() {
    od -An -v -tu4 -w56 -j 64 -N 560 good | awk -v kind="$1" -v flags="$2" '$1 == kind && (flags == "any" || $2 == flags) { print 64 + (NR - 1) * 56; found = 1; exit } END { exit !found }'
}
load_code=$(header 1 5)
load_data=$(header 1 6)
stack=$(header 1685382481 any)
relro=$(header 1685382482 any)

# corrupt WHAT OFFSET OCTAL_BYTES
corrupt() {
    cp good bad
    # shellcheck disable=SC2059
    printf "$3" | dd of=bad bs=1 seek="$2" conv=notrunc 2>/dev/null
    if xsh /xld/dev/lab/verify.xsh -- bad 2>/dev/null; then echo "verify-controls: accepted: $1" >&2; exit 1; fi
    echo "verify-controls: rejected: $1"
}
corrupt "bad magic" 0 'X'
corrupt "writable code" $((load_code + 4)) '\007'
corrupt "executable stack" $((stack + 4)) '\007'
corrupt "missing stack header" "$stack" '\006'
corrupt "entry point outside code" 24 '\001\000\000\000'
corrupt "overlapping segments" $((load_data + 16)) '\000\000\040\000'
corrupt "segment past the end of the file" $((load_data + 34)) '\377'
corrupt "memory size below file size" $((load_code + 40)) '\001\000\000\000'
corrupt "misaligned segment" $((load_code + 8)) '\001'
corrupt "section table past the end of the file" 43 '\177'
corrupt "missing RELRO header" "$relro" '\000\000\000\000'
corrupt "RELRO memory size below its file size" $((relro + 40)) '\001\000\000\000\000\000\000\000'
corrupt "RELRO ending inside a page" $((relro + 40)) '\100\000\000\000\000\000\000\000'
corrupt "RELRO starting after its first section" $((relro + 16)) '\010\000\000\000\000\000\000\000'
shoff=$(readelf -hW good | gawk '/Start of section headers/ { print $5 }')
pad_index=$(readelf -SW good | gawk 'match($0, /\[ *([0-9]+)\] \.relro_padding/, m) { print m[1]; exit }')
corrupt "missing .relro_padding" $((shoff + pad_index * 64)) '\000\000\000\000'
corrupt ".relro_padding short of the page end" $((shoff + pad_index * 64 + 32)) '\020\000\000\000\000\000\000\000'
head -c 100 good >bad
if xsh /xld/dev/lab/verify.xsh -- bad 2>/dev/null; then echo "verify-controls: accepted a truncated file" >&2; exit 1; fi
echo "verify-controls: rejected: truncated file"
