#!/bin/sh
# --build-id writes a note that depends on the contents.
. "$(dirname "$0")/common.inc"

for value in 30 31; do
    cc a$value <<EOF
#include "sys.h"
int main(void) { return $value; }
EOF
    link -static --build-id=sha1 -o out$value a$value.o
    run $value ./out$value
    llvm-readelf -n out$value | awk '/Build ID/ { print $3 }' >id$value
    [ "$(wc -c <id$value)" -eq 41 ] || fail "no 20-byte build ID"
done
if cmp -s id30 id31; then fail "different programs have the same build ID"; fi
link -static --build-id=none -o none a30.o
if llvm-readelf -n none | grep -q 'Build ID'; then fail "--build-id=none wrote a note"; fi
