# Reads the unit ledger. It knows dependencies and ownership, never test results.
# mode: check, status or field. unit names the unit for field.
BEGIN {
    FS = "\t"
    while ((getline line < briefs) > 0) if (line ~ /^## /) { id = substr(line, 4); section[id] = 1 }
    close(briefs)
}
function err(s) { print "ledger: " s > "/dev/stderr"; bad = 1 }
function visit(id,   a, n, i, d) {
    if (mark[id] == 1) { err("dependency cycle at " id); return }
    if (mark[id] == 2) return
    mark[id] = 1
    if (needs[id] != "-") {
        n = split(needs[id], a, ",")
        for (i = 1; i <= n; i++) { d = a[i]; if (!(d in states)) err(id " needs unknown unit " d); else visit(d) }
    }
    mark[id] = 2
}
function done(id) { return states[id] == "landed" || states[id] == "accepted" }
function missing(id,   a, n, i, list) {
    if (needs[id] == "-") return ""
    n = split(needs[id], a, ",")
    for (i = 1; i <= n; i++) if (!done(a[i])) list = list (list == "" ? "" : ",") a[i]
    return list
}
/^#/ || NF == 0 { next }
{
    if (NF != 6 || $1 !~ /^[a-z][a-z0-9-]*$/ || $2 !~ /^(cheap|strong|coordinator)$/ || $4 !~ /^(pending|blocked|landed|accepted)$/ || $3 == "" || $5 == "" || $6 == "") { err("invalid row " NR ": " $0); next }
    if ($1 in states) { err("duplicate unit " $1); next }
    ids[++count] = $1; worker[$1] = $2; needs[$1] = $3; states[$1] = $4; owns[$1] = $5; check[$1] = $6
}
END {
    if (count == 0) err("no units")
    for (i = 1; i <= count; i++) visit(ids[i])
    for (i = 1; i <= count; i++) {
        id = ids[i]
        if (done(id) && missing(id) != "") err(id " is " states[id] " but needs " missing(id))
        if (!done(id) && !(id in section)) err("no brief for " id " in " briefs)
    }
    for (id in section) if (!(id in states)) err("brief for unknown unit " id)
    if (bad) exit 2
    if (mode == "field" && !(unit in states)) { err("no historical unit " unit); exit 2 }
    if (mode == "check") { print "ledger: " count " units, consistent"; exit }
    if (mode == "field") {
        if (field == "check") print check[unit]
        else if (field == "owns") { gsub(/\+/, "", owns[unit]); print owns[unit] }
        else { err("unknown field " field); exit 2 }
        exit
    }
    if (mode == "status") {
        for (i = 1; i <= count; i++) totals[states[ids[i]]]++
        printf "units: %d accepted, %d landed, %d pending, %d blocked\n", totals["accepted"], totals["landed"], totals["pending"], totals["blocked"]
        exit
    }
    err("unknown mode " mode); exit 2
}
