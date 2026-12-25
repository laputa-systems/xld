# Assigns each counted donor case to the unit whose rule in conformance/packs.tsv matches first. Files: packs.tsv, cases.tsv.
# want=UNIT prints that unit's case ids. Without it, prints each unit's count per machine and fails if a case has no unit.
# units=FILE fails if a rule names a unit that the ledger lacks.
BEGIN {
    FS = "\t"
    if (units != "") while ((getline line < units) > 0) { split(line, part, "\t"); known[part[1]] = 1 }
}
/^#/ || NF == 0 { next }
FNR == NR && units != "" && !($1 in known) { print "packs: no such unit: " $1 > "/dev/stderr"; bad = 1 }
FNR == NR { rules++; unit[rules] = $1; pattern[rules] = $2; next }
$1 !~ /^donor\// || $4 == "excluded" { next }
{
    text = substr($1, 7) " " $5
    sub(/ $/, "", text)
    owner = ""
    for (i = 1; i <= rules && owner == ""; i++) if (text ~ pattern[i]) owner = unit[i]
    if (owner == "") { print "packs: no unit owns " $1 > "/dev/stderr"; bad = 1; next }
    if (want == owner && !($1 in listed)) { listed[$1] = 1; print $1 }
    count[owner "\t" $2]++
}
END { if (want == "" && units == "") for (key in count) print key "\t" count[key]; exit bad }
