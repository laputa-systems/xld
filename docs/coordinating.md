# Coordinating

The coordinator owns `dev/`, `conformance/`, the shared contracts, and integration. Open work and owner holds are in `work/tickets/` and `work/decisions/`; the historical unit ledger is evidence, not a queue. Use the existing usr work reader and orchestration to inspect prerequisites and reservations. A query is not dispatch authority.

For each ticket, review its scope and checks, inspect the complete diff, run its checks and the score ratchet, and preserve recorded passes. A worker reports exact commands and exit codes. Do not remove a hold or claim acceptance by editing prose.

## Scoring x86_64

On a native amd64 host with Docker, in a checkout of origin/main: `make setup`, `make score`, `make record`, then commit `conformance/passing.tsv`. The suite takes about two minutes with `XLD_JOBS=12`. Use a fresh clone, and expect files that the lab's container wrote under `.work/` to belong to root. `XLD_JOBS` sets the number of cases run at once. Do it after each group of landings on the critical path.

## What to look for in a diff

- An option accepted and ignored, a `failure.unsupported` removed without an implementation, or an error turned into a default.
- Special cases that only a test would hit.
- Unchecked arithmetic on input values; map iteration order reaching the output.
- Weakened or deleted tests.
- A changed contract that other claimed units use.

## The judge

- `conformance/cases.tsv` freezes each case by digest. A case counts only if the donor passes it twice and two control linkers, one that always fails and one that writes a stub, fail it. The rest are excluded with a reason.
- `make freeze` renews the table for the processor of the host's lab, after a change to the lab or the ladder. Rows of the other processor's donor cases stay. Do it on both hosts.
- `make controls` proves that each check rejects what it should. Run it after any change in `dev/` or `conformance/`.
- `conformance/passing.tsv` records passes and may only grow. `native` means a processor of that kind ran it; `emulated` is weaker and is upgraded on a native host. Donor cases run only natively, so each processor needs its own host: `make score && make record` there, then commit the table.
- `conformance/packs.tsv` gives each counted donor case to one unit. A pack whose cases need a dynamic
  output is separate from the packs `static-gate` needs, so static qualification never waits on dynamic work.

Landed means the checks passed when merged. Accepted means the coordinator has seen the unit's cases pass natively on both processors; only the coordinator writes it.

## Limits

The owner decides on another repository, a release, a default linker, crabc artifacts, and graduation. Blocked units stay blocked until then. See `qualification.md`.
