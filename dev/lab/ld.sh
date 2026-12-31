#!/bin/sh
# Stands in as ./ld and ./mold in a case's directory. The suite runner picks the linker through XLD_LINKER.
# reject and hollow are controls: a case that either of them passes proves nothing about a linker.
set -eu

if [ -n "${XLD_ARGV_LOG:-}" ]; then printf '%s\n' "$@" "--end-of-link--" >>"$XLD_ARGV_LOG"; fi

output=a.out
previous=
for argument in "$@"; do
    case "$previous" in -o | --output) output=$argument ;; *) ;; esac
    case "$argument" in --output=*) output=${argument#--output=} ;; *) ;; esac
    previous=$argument
done

invoke() {
    case "$XLD_LINKER" in
        xld) xsh /xld/src/main.xsh -- "$@" ;;
        hybrid) "${XLD_NATIVE_BIN:-/xld/.work/tmp/hybrid/xld-native}" "$@" ;;
        donor) /opt/donor/mold "$@" ;;
        reject) echo "mold: error: rejected" >&2; return 1 ;;
        hollow) printf '#!/bin/sh\nexit 0\n' >"$output"; chmod 755 "$output" ;;
        *) echo "ld.sh: unknown XLD_LINKER $XLD_LINKER" >&2; return 2 ;;
    esac
}

if [ -z "${XLD_VERIFY:-}" ]; then
    invoke "$@"
    exit
fi

# Ladder rungs also require a well-formed image, and the same bytes from a second link.
invoke "$@"
if [ -f "$output" ]; then
    xsh /xld/dev/lab/verify.xsh -- "$output"
    cp "$output" "$output.first-link"
    invoke "$@"
    cmp "$output.first-link" "$output" || { echo "ld.sh: two identical links gave different bytes" >&2; exit 1; }
    rm -f "$output.first-link"
fi
