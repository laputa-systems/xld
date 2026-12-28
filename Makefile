TOOLS := $(CURDIR)/.work/tools
XSH := $(TOOLS)/xsh
XSHT := $(TOOLS)/xsht
CASES := conformance/cases.tsv conformance/passing.tsv
.PHONY: setup check unit command cases regress score ratchet record controls status next brief claim land freeze vectors perf perf-record quality quality-record

setup:
	sh dev/setup.sh
check: setup
	sh dev/ledger.sh check
	awk -v units=conformance/units.tsv -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv
	$(XSHT) check src tests dev
	$(XSHT) test
	$(XSH) dev/purity.xsh
unit: check command
command:
	@test -n "$(UNIT)" || { echo "usage: make unit UNIT=name" >&2; exit 2; }
	@command=$$(sh dev/ledger.sh field "$(UNIT)" check) && echo "unit $(UNIT): $$command" && PATH="$(TOOLS):$$PATH" sh -c "$$command" && echo "unit $(UNIT): passed"
cases:
	sh dev/cases.sh $(ONLY)
regress:
	sh dev/cases.sh recorded
score:
	sh dev/score.sh
ratchet: score
	awk -v mode=ratchet -f dev/score.awk $(CASES) .work/score.tsv
perf:
	sh dev/perf.sh
perf-record:
	sh dev/perf.sh --record
quality:
	sh dev/quality.sh
quality-record:
	sh dev/quality.sh --record
record:
	awk -v mode=ratchet -f dev/score.awk $(CASES) .work/score.tsv
	awk -v mode=record -f dev/score.awk $(CASES) .work/score.tsv > .work/passing.new
	{ grep '^#' conformance/passing.tsv; cat .work/passing.new; } > .work/passing.tsv
	mv .work/passing.tsv conformance/passing.tsv
controls: check
	sh dev/controls.sh
status:
	@sh dev/ledger.sh status
	@awk -F '\t' '/^#/ { next } FNR == NR { if ($$4 != "excluded") { total[$$2 " " $$4]++; gate[$$1 "\t" $$2] = $$4 } next } ($$1 "\t" $$2) in gate { pass[$$2 " " gate[$$1 "\t" $$2]]++ } END { for (k in total) print "recorded: " k ": " pass[k] + 0 " of " total[k] }' $(CASES) | sort
next:
	@git fetch -q --prune origin
	@REVISION=origin/main sh dev/ledger.sh next
brief:
	@sh dev/ledger.sh brief "$(UNIT)"
claim:
	@sh dev/claim.sh "$(UNIT)"
land:
	sh dev/land.sh $(UNIT)
vectors:
	sh dev/lab.sh sh dev/lab/vectors.sh x86_64
	sh dev/lab.sh sh dev/lab/vectors.sh aarch64
freeze:
	sh dev/freeze.sh
