# Sourced by every rung. The suite runner sets MACHINE (x86_64 or aarch64) and EXEC (empty when native, else an emulator).
# A rung runs in its own empty directory, where ./ld is the linker under test. Any failing command fails the rung.
set -eu
SYSROOT=/opt/sysroot/$MACHINE
TRIPLE=$MACHINE-alpine-linux-musl
case "$MACHINE" in
    x86_64) EMULATION=elf_x86_64 ;;
    aarch64) EMULATION=aarch64linux ;;
    *) echo "no such machine: $MACHINE" >&2; exit 2 ;;
esac

fail() { echo "rung: $*" >&2; exit 1; }

# asm NAME: assembles standard input into NAME.o.
asm() { clang --target="$TRIPLE" -c -o "$1.o" -x assembler -; }

# cc NAME [FLAG...]: compiles C without a libc into NAME.o. sys.h supplies _start, which calls main, and write and exit.
cc() {
    name=$1
    shift
    clang --target="$TRIPLE" -I "$(dirname "$0")" -std=c11 -O1 -ffreestanding -fno-builtin -fno-pic -fno-pie -fno-stack-protector \
        -fno-asynchronous-unwind-tables -fno-ident "$@" -c -o "$name.o" -xc -
}

# musl_cc NAME [FLAG...]: compiles C against the musl sysroot into NAME.o.
musl_cc() {
    name=$1
    shift
    clang --target="$TRIPLE" --sysroot="$SYSROOT" -O1 "$@" -c -o "$name.o" -xc -
}

# link ARG...: must succeed.
link() { ./ld -m "$EMULATION" "$@" || fail "link failed: $*"; }

# refuse PATTERN ARG...: the link must fail with PATTERN on standard error and leave no output. The output must be "bad".
refuse() {
    pattern=$1
    shift
    rm -f bad
    status=0
    ./ld -m "$EMULATION" -o bad "$@" >refuse.out 2>refuse.err || status=$?
    cat refuse.err >&2
    [ "$status" -eq 1 ] || fail "expected a refusal with status 1, got $status: $*"
    [ ! -e bad ] || fail "a failed link left its output behind"
    grep -q -E -- "$pattern" refuse.err || fail "the refusal does not say $pattern"
    if grep -q "unsupported" refuse.err; then fail "refused as unsupported, not for the right reason"; fi
}

# run EXPECTED_STATUS FILE: runs FILE and leaves its output in run.out.
run() {
    status=0
    # shellcheck disable=SC2086
    $EXEC "$2" >run.out || status=$?
    [ "$status" -eq "$1" ] || fail "$2 exited $status, expected $1"
}

# prints TEXT: run.out must be exactly TEXT and a newline.
prints() { [ "$(cat run.out)" = "$1" ] || fail "printed '$(cat run.out)', expected '$1'"; }
