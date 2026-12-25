# Joins the frozen cases, the recorded passes and one suite run. Files, in order: cases.tsv, passing.tsv, the run.
# mode=report prints the score and what blocks the most cases. mode=ratchet fails if a recorded pass was lost.
# mode=record prints the new passing.tsv. mode=require fails unless every case in the run passes.
BEGIN { FS = OFS = "\t"; file = 0 }
FNR == 1 { file++ }
/^#/ || NF == 0 { next }
{ key = $1 OFS $2 }
file == 1 { sha[key] = $3; gate[key] = $4; next }
file == 2 { recorded[key] = $3; next }
{
    if (!(key in gate)) { print "score: " $1 " on " $2 " is not in conformance/cases.tsv; the coordinator must freeze it" > "/dev/stderr"; bad = 1; next }
    if ($5 != sha[key]) { print "score: " $1 " on " $2 " is not the case that was frozen; restore it, or the coordinator must refreeze" > "/dev/stderr"; bad = 1; next }
    ran[key] = 1; status[key] = $4; how[key] = $3; detail[key] = $6
    machines[$2] = $3
}
function blocker(text) {
    if (text !~ /^xld: error: /) return ""
    sub(/^xld: error: /, "", text)
    if (text ~ /^unsupported: /) { sub(/^unsupported: /, "", text); sub(/^[^ ]*: /, "", text); text = "unsupported: " text }
    else if (text ~ /malformed: /) sub(/^.*malformed: /, "malformed: ", text)
    else sub(/:.*/, "", text)
    if (text ~ /relocation type/) sub(/ in [^ ]*$/, "", text)
    if (text ~ /option --?[A-Za-z]/) sub(/=.*/, "=", text)
    if (text ~ /option -[lL]/) text = "unsupported: option " substr(text, 21, 2)
    return text
}
END {
    if (mode == "record") {
        for (key in recorded) if (key in gate && gate[key] != "excluded" && !(key in ran)) print key, recorded[key] | "LC_ALL=C sort"
        for (key in ran) if (status[key] == "pass" && gate[key] != "excluded") print key, ((recorded[key] == "native") ? "native" : how[key]) | "LC_ALL=C sort"
        exit bad
    }
    for (key in gate) if (gate[key] != "excluded" && key in ran) {
        split(key, part, OFS)
        cell = gate[key] " " part[2] " " how[key]
        total[cell]++
        if (status[key] == "pass") passed[cell]++
        else {
            failing++
            reason = blocker(detail[key])
            if (reason == "") reason = "wrong result or refusal; see the case log"
            blocked[reason]++
            if (mode == "require") { print "case: " part[1] " on " part[2] ": " status[key] ": " detail[key] > "/dev/stderr"; bad = 1 }
        }
    }
    if (mode == "require") {
        for (key in ran) if (gate[key] == "excluded") { split(key, part, OFS); print "case: " part[1] " on " part[2] " is excluded and proves nothing" > "/dev/stderr"; bad = 1 }
        for (cell in total) print "cases: " cell ": " passed[cell] + 0 " of " total[cell] " pass" | "LC_ALL=C sort"
        exit bad
    }
    if (mode == "ratchet") {
        for (key in recorded) {
            split(key, part, OFS)
            if (!(part[2] in machines) || (part[1] ~ /^donor/ && machines[part[2]] != "native")) continue
            if (status[key] != "pass") { print "ratchet: lost " part[1] " on " part[2] ": " status[key] " " detail[key] > "/dev/stderr"; bad = 1 }
        }
        for (key in ran) if (status[key] == "pass" && gate[key] != "excluded" && !(key in recorded)) gained++
        if (!bad) print "ratchet: no recorded pass was lost, " gained + 0 " gained"
        exit bad
    }
    for (cell in total) print "score: " cell ": " passed[cell] + 0 " of " total[cell] | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    if (failing) print "what stops the most failing cases first:"
    for (reason in blocked) printf "%6d  %s\n", blocked[reason], reason | "LC_ALL=C sort -k1,1nr -k2 | head -n 15"
    exit bad
}
