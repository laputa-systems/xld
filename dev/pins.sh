# Sourced by the setup and lab scripts: reads pins from tools.toml and sources.lock.json. Needs ROOT.
pin() {
    awk -v section="[$1]" -v key="$2" '$0 == section { on = 1; next } /^\[/ { on = 0 } on && $1 == key { gsub(/"/, "", $3); print $3 }' "$ROOT/tools.toml"
}

digest() {
    sum=$(PATH="$PATH:/sbin" sha256sum "$1" 2>/dev/null) || sum=$(shasum -a 256 "$1") || return 1
    echo "${sum%% *}"
}

DONOR_COMMIT=$(awk '/"name": "mold"/ { on = 1 } on && /"commit"/ { gsub(/[",]/, "", $2); print $2; exit }' "$ROOT/sources.lock.json")
[ -n "$DONOR_COMMIT" ] || { echo "pins: sources.lock.json has no mold commit" >&2; exit 1; }
