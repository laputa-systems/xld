XSHT ?= $(CURDIR)/.work/tools/xsht
.PHONY: setup check controls manifest oracle
setup:
	sh dev/setup.sh
check: setup
	$(XSHT) check src tests
	$(XSHT) test
	sh dev/check.sh
controls: check
	sh dev/controls.sh
manifest:
	sh dev/manifest.sh > .work/tmp/cases.tsv && mv .work/tmp/cases.tsv conformance/cases.tsv
oracle:
	sh dev/oracle-controls.sh
