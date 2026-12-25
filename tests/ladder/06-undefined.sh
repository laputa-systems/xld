#!/bin/sh
# An undefined symbol fails the link by name.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int nowhere(void);
int main(void) { return nowhere(); }
EOF
cc b <<EOF
int nowhere(void) { return 9; }
EOF
link -static -o out a.o b.o
run 9 ./out
refuse 'undefined symbol: nowhere' -static a.o
