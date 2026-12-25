#!/bin/sh
# Runs in the pinned XSH image as rustc's linker for a tiny allocating stub: copies
# every object input and fakes the output.
set -eu
dest=/out/stub-inputs
rm -rf "$dest"
mkdir -p "$dest"
output=/tmp/entry-link-output
previous=
index=0
for argument in "$@"; do
    if [ "$previous" = "-o" ]; then output=$argument; fi
    previous=$argument
    case "$argument" in
        *.o)
            if [ -f "$argument" ]; then
                cp "$argument" "$dest/$(printf '%03d' "$index")-$(basename "$argument")"
                index=$((index + 1))
            fi
            ;;
    esac
done
[ "$index" -gt 0 ] || { echo "capture_entry_linker: no object inputs" >&2; exit 1; }
printf '#!/bin/sh\nexit 0\n' >"$output"
chmod 755 "$output"
