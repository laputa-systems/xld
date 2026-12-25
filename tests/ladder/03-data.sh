#!/bin/sh
# Strings, pointers in initialized data, and writable data.
. "$(dirname "$0")/common.inc"

cc a <<EOF
#include "sys.h"
extern const char *words[];
extern int counter;
int main(void) { for (int i = 0; i < 3; i++) { put(words[i]); counter += i; } return counter; }
EOF
cc b <<EOF
const char *words[] = {"one ", "two ", "three\n"};
int counter = 7;
EOF
link -static -o out a.o b.o
run 10 ./out
prints "one two three"
