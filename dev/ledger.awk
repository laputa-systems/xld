# Reads the unit ledger. It knows dependencies and ownership, never test results.
# A unit is claimed while the branch hill/UNIT exists on origin; claims lists those units.
# mode: check, status, next, brief or field. unit names the unit for brief and field.
BEGIN {
    FS = "\t"
    while ((getline line < briefs) > 0) if (line ~ /^## /) { id = substr(line, 4); section[id] = 1 }
    close(briefs)
    n = split(claims, list, " ")
    for (i = 1; i <= n; i++) claimed[list[i]] = 1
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
# A path with a leading + is shared: git merges what its writers do. Only two exclusive claims can clash.
function overlap(x, y,   a, b, n, m, i, j) {
    n = split(owns[x], a, ","); m = split(owns[y], b, ",")
    for (i = 1; i <= n; i++) for (j = 1; j <= m; j++) if (a[i] !~ /^\+/ && b[j] !~ /^\+/ && (index(a[i], b[j]) == 1 || index(b[j], a[i]) == 1)) return a[i]
    return ""
}
function clash(id,   i) {
    for (i = 1; i <= count; i++) if (ids[i] != id && ids[i] in claimed && !done(ids[i]) && overlap(id, ids[i]) != "") return ids[i]
    return ""
}
function blocked_by(id,   other) {
    if (states[id] != "pending") return "it is " states[id]
    if (missing(id) != "") return "it needs " missing(id)
    if (id in claimed) return "it is claimed"
    other = clash(id)
    if (other != "") return other " is claimed and owns the same files"
    return ""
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
    if ((mode == "brief" || mode == "field") && !(unit in states)) { err("no unit " unit "; see make next"); exit 2 }
    if (mode == "check") { print "ledger: " count " units, consistent"; exit }
    if (mode == "field") {
        if (field == "check") print check[unit]
        else if (field == "owns") { gsub(/\+/, "", owns[unit]); print owns[unit] }
        else if (field == "blocked") print blocked_by(unit)
        else { err("unknown field " field); exit 2 }
        exit
    }
    if (mode == "brief") {
        print "Unit: " unit "\nWorker: " worker[unit] "\nNeeds: " needs[unit] "\nState: " states[unit] "\nWrite only (+ means shared with other units): " owns[unit] "\nCheck: " check[unit] "\n"
        while ((getline line < briefs) > 0) { if (line ~ /^## /) on = (substr(line, 4) == unit); else if (on) print line }
        exit
    }
    if (mode == "next") {
        for (i = 1; i <= count; i++) if (blocked_by(ids[i]) == "") print ids[i] "\t" worker[ids[i]] "\t" owns[ids[i]]
        for (i = 1; i <= count; i++) if (states[ids[i]] == "pending" && missing(ids[i]) == "" && blocked_by(ids[i]) != "") print "# " ids[i] ": " blocked_by(ids[i])
        exit
    }
    if (mode == "status") {
        for (i = 1; i <= count; i++) totals[states[ids[i]]]++
        printf "units: %d accepted, %d landed, %d pending, %d blocked\n", totals["accepted"], totals["landed"], totals["pending"], totals["blocked"]
        for (i = 1; i <= count; i++) if (ids[i] in claimed && !done(ids[i])) print "claimed: " ids[i]
        exit
    }
    err("unknown mode " mode); exit 2
}
