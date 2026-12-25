#!/bin/sh
# Two strong definitions fail the link; a local symbol of the same name does not.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
int value(void) { return 6; }
int main(void) { return value(); }
EOF
cc local <<EOF
static int value(void) { return 1; }
int (*keep)(void) = value;
EOF
cc again <<EOF
int value(void) { return 7; }
EOF
link -static -o out a.o local.o
run 6 ./out
refuse 'duplicate symbol: .*value' -static a.o again.o
