#!/bin/sh
# -L and -l find an archive, in directory order, and a missing library is named.
. "$(dirname "$0")/common.inc"

cc main <<EOF
#include "sys.h"
int which(void);
int main(void) { return which(); }
EOF
mkdir one two
cc x <<EOF
int which(void) { return 1; }
EOF
llvm-ar rcs one/libwhich.a x.o
cc x <<EOF
int which(void) { return 2; }
EOF
llvm-ar rcs two/libwhich.a x.o
link -static -o out main.o -Lone -Ltwo -lwhich
run 1 ./out
link -static -o other main.o -L two -L one -l which
run 2 ./other
refuse 'library not found: absent' -static main.o -labsent
