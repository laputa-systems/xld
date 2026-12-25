#!/bin/sh
# In the lab: records what the donor writes for each relocation type and boundary value, in conformance/vectors/MACHINE.tsv.
# Usage: vectors.sh MACHINE
set -eu

machine=$1
out=/xld/conformance/vectors/$machine.tsv
work=$(mktemp -d /tmp/vectors.XXXXXX)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
place=0x10000000

# vector KIND_NAME KIND BEFORE_HEX WIDTH SYMBOL ADDEND
vector() {
    directive=$(printf '%s' "$3" | sed 's/../0x&, /g; s/, $//')
    cat >a.s <<EOF
    .globl _start, target
    .set target, $5
    .section .text, "ax"
_start:
    .reloc ., $1, target + ($6)
    .byte $directive
    .zero 16
EOF
    clang --target="$machine-alpine-linux-musl" -c -o a.o a.s
    if /opt/donor/mold -m "$emulation" -static --no-relax --section-start=.text=$place -o a a.o 2>err; then
        llvm-objcopy -O binary -j .text a text
        after=$(od -An -v -tx1 -N "$4" text)
        after=$(printf '%s' "$after" | tr -d ' \n')
    elif grep -q 'out of range' err; then
        after="out-of-range"
    elif grep -q -i 'align' err; then
        after=misaligned
    else
        echo "vectors: $1 $5 $6: $(cat err)" >&2
        return 1
    fi
    # Values are signed 64-bit decimals, as XSH's Int holds them.
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$((place))" "$(($5))" "$(($6))" "$3" "$after" >>rows
}

# absolute NAME KIND BEFORE WIDTH: symbol values around every field boundary.
absolute() {
    for symbol in 0 1 0x7f 0x80 0xff 0x100 0xfff 0x1000 0x7fff 0x8000 0xffff 0x10000 0x12345678 0x7fffffff 0x80000000 0xffffffff 0x100000000 \
        0x7fffffffffff 0x123456789abcdef0 0xffffffffffff8000 0xffffffffffff7fff 0xffffffffffffff80 0xffffffffffffff7f 0xffffffff80000000 0xffffffff7fffffff; do
        vector "$1" "$2" "$3" "$4" "$symbol" 0
    done
    vector "$1" "$2" "$3" "$4" 0x40 -16
    vector "$1" "$2" "$3" "$4" 0x40 16
}

# relative NAME KIND BEFORE WIDTH STEP REACH: distances from the place up to and past REACH.
relative() {
    for distance in 0 "$5" "-$5" "$6 - $5" "$6" "-$6" "-$6 - $5"; do
        vector "$1" "$2" "$3" "$4" "$place + $distance" 0
    done
    vector "$1" "$2" "$3" "$4" "$place + $5 * 8" "-$5 * 4"
}

: >rows
case "$machine" in
    x86_64)
        emulation=elf_x86_64
        absolute R_X86_64_64 1 0000000000000000 8
        absolute R_X86_64_32 10 00000000 4
        absolute R_X86_64_32S 11 00000000 4
        absolute R_X86_64_16 12 0000 2
        absolute R_X86_64_8 14 00 1
        relative R_X86_64_PC64 24 0000000000000000 8 1 0x1000000
        relative R_X86_64_PC32 2 00000000 4 1 0x80000000
        relative R_X86_64_PLT32 4 00000000 4 1 0x80000000
        relative R_X86_64_PC16 13 0000 2 1 0x8000
        relative R_X86_64_PC8 15 00 1 1 0x80
        ;;
    aarch64)
        emulation=aarch64linux
        absolute R_AARCH64_ABS64 257 0000000000000000 8
        absolute R_AARCH64_ABS32 258 00000000 4
        absolute R_AARCH64_ABS16 259 0000 2
        relative R_AARCH64_PREL64 260 0000000000000000 8 1 0x1000000
        relative R_AARCH64_PREL32 261 00000000 4 1 0x80000000
        relative R_AARCH64_PREL16 262 0000 2 1 0x8000
        absolute R_AARCH64_MOVW_UABS_G0 263 010080d2 4
        absolute R_AARCH64_MOVW_UABS_G0_NC 264 010080f2 4
        absolute R_AARCH64_MOVW_UABS_G1 265 0100a0d2 4
        absolute R_AARCH64_MOVW_UABS_G1_NC 266 0100a0f2 4
        absolute R_AARCH64_MOVW_UABS_G2 267 0100c0d2 4
        absolute R_AARCH64_MOVW_UABS_G2_NC 268 0100c0f2 4
        absolute R_AARCH64_MOVW_UABS_G3 269 0100e0d2 4
        relative R_AARCH64_LD_PREL_LO19 273 01000058 4 4 0x100000
        relative R_AARCH64_ADR_PREL_LO21 274 01000010 4 1 0x100000
        relative R_AARCH64_ADR_PREL_PG_HI21 275 01000090 4 0x1000 0x100000000
        relative R_AARCH64_ADR_PREL_PG_HI21 275 01000090 4 0x7ff 0x100000000
        absolute R_AARCH64_ADD_ABS_LO12_NC 277 21000091 4
        absolute R_AARCH64_LDST8_ABS_LO12_NC 278 21004039 4
        for entry in "LDST16 284 21004079 2" "LDST32 285 210040b9 4" "LDST64 286 210040f9 8" "LDST128 299 2100c03d 16"; do
            # shellcheck disable=SC2086
            set -- $entry
            for symbol in 0 $4 $((4096 - $4)) 0x1000 $((0x12345000 + 32 * $4)); do vector "R_AARCH64_$1_ABS_LO12_NC" "$2" "$3" 4 "$symbol" 0; done
        done
        relative R_AARCH64_TSTBR14 279 01000036 4 4 0x8000
        relative R_AARCH64_CONDBR19 280 00000054 4 4 0x100000
        # Farther branches get a range-extension thunk, which is not this field's arithmetic.
        for distance in 0 4 -4 0x7fffffc -0x8000000; do
            vector R_AARCH64_JUMP26 282 00000014 4 "$place + $distance" 0
            vector R_AARCH64_CALL26 283 00000094 4 "$place + $distance" 0
        done
        ;;
    *) echo "vectors: no such machine: $machine" >&2; exit 2 ;;
esac
{ printf '# name\tkind\tplace\tsymbol\taddend\tbefore\tafter\n'; cat rows; } >"$out"
echo "vectors: $machine: $(grep -c '' rows) from the donor"
