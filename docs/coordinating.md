# Coordinating

The coordinator owns `dev/`, `conformance/`, the shared contracts, and main. Workers own one unit each on a branch `hill/UNIT`.

## The loop

1. `make next` lists units that can start. `make status` shows claims and recorded passes.
2. `make claim UNIT=x` creates `origin/hill/x`, which fails if it exists, and a worktree in `.work/wt/x`. Start a worker there with the unit's name and `docs/hillclimb.md`.
3. When a worker reports, read the whole diff: `git diff origin/main...origin/hill/x`. Look for the list below.
4. `make land UNIT="x y"` from a clean checkout of origin/main. It merges, runs each unit's check, the native tests, the purity audit and the score, and pushes only if no recorded pass is lost. A failure lands nothing.
5. Pull, retire the worktrees, claim what became ready.

`cheap` units suit a small model. `strong` ones set a design that others build on: give them the best model available or more review.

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
- `conformance/packs.tsv` gives each counted donor case to one unit.

Landed means the checks passed when merged. Accepted means the coordinator has seen the unit's cases pass natively on both processors; only the coordinator writes it.

## Limits

The owner decides on another repository, a release, a default linker, crabc artifacts, and graduation. Blocked units stay blocked until then. See `qualification.md`.
