#!/bin/sh
# --gc-sections drops unreachable sections, and what they need.
. "$(dirname "$0")/common.inc"

cc a -ffunction-sections -fdata-sections <<EOF
#include "sys.h"
int nowhere(void);
char dead_data[100000] = {1};
int dead(void) { return nowhere() + dead_data[5]; }
__attribute__((section("kept"), used, retain)) static const char marker[] = "KEPT-MARKER";
static int live(void) { return 22; }
int (*volatile pointer)(void) = live;
int main(void) { return pointer(); }
EOF
link -static --gc-sections -o out a.o
run 22 ./out
[ "$(wc -c <out)" -lt 100000 ] || fail "dead data was kept"
grep -q KEPT-MARKER out || fail "a retained section was dropped"
refuse 'undefined symbol: nowhere' -static --no-gc-sections a.o
