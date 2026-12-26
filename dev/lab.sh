#!/bin/sh
# Runs a command in the lab image, with this checkout mounted at /xld and no network. Builds the image when its pins change.
# Usage: lab.sh COMMAND [ARG...]
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/dev/pins.sh"
command -v docker >/dev/null 2>&1 || { echo "lab: docker is required; without it nothing is judged" >&2; exit 1; }
case "$(uname -m)" in
    arm64 | aarch64) TARGET=aarch64-linux-musl PLATFORM=linux/arm64 ;;
    x86_64) TARGET=x86_64-linux-musl PLATFORM=linux/amd64 ;;
    *) echo "lab: no lab for $(uname -m)" >&2; exit 1 ;;
esac

mkdir -p "$ROOT/.work/tmp"
KEY=$(mktemp "$ROOT/.work/tmp/lab-key.XXXXXX")
{ cat "$ROOT/dev/lab/Dockerfile" "$ROOT/tools.toml"; echo "$DONOR_COMMIT"; } >"$KEY"
TAG=xld-lab:$(digest "$KEY" | cut -c1-16)
rm -f "$KEY"
if ! docker image inspect "$TAG" >/dev/null 2>&1; then
    echo "lab: building $TAG; the first build takes several minutes" >&2
    docker build --platform "$PLATFORM" -t "$TAG" \
        --build-arg "DONOR_COMMIT=$DONOR_COMMIT" \
        --build-arg "XSH_URL=$(pin "targets.$TARGET" url)" --build-arg "XSH_SHA256=$(pin "targets.$TARGET" sha256)" \
        --build-arg "XSHT_URL=$(pin "xsht.$TARGET" url)" --build-arg "XSHT_SHA256=$(pin "xsht.$TARGET" sha256)" \
        "$ROOT/dev/lab" >&2
fi
exec docker run --rm --network none --pids-limit 4096 --memory 16g --security-opt no-new-privileges \
    -e "XLD_CASE_SECONDS=${XLD_CASE_SECONDS:-}" -v "$ROOT:/xld" "$TAG" "$@"
