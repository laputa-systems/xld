#!/bin/sh
# Linux-host controls: replay must pass on the committed records and reject a tampered record.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
for record in conformance/oracle/*.record; do
    name=${record##*/}; name=${name%.record}
    sh dev/oracle.sh replay "$name"
    cp "$record" .work/tmp/record.original
    sed 's/^output_sha256 .*/output_sha256 0000/;s/^exit_status 1$/exit_status 0/' "$record" > "$record.tampered" && mv "$record.tampered" "$record"
    if cmp -s "$record" .work/tmp/record.original; then mv .work/tmp/record.original "$record"; continue; fi
    if sh dev/oracle.sh replay "$name" >/dev/null 2>&1; then mv .work/tmp/record.original "$record"; echo "oracle-controls: accepted tampered record for $name" >&2; exit 1; fi
    mv .work/tmp/record.original "$record"
    echo "oracle-controls: rejected tampered record for $name"
done
