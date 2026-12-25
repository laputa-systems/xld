#!/bin/sh
# A call to a function in another object.
. "$(dirname "$0")/common.inc"

cc main <<EOF
#include "sys.h"
int answer(int);
int main(void) { return answer(20); }
EOF
cc answer <<EOF
int answer(int x) { return x * 2 + 3; }
EOF
link -static -o out main.o answer.o
run 43 ./out
link -static -o swapped answer.o main.o
run 43 ./swapped
