# Working on a unit

For a worker with one unit. Coordinators read `coordinating.md`.

## The loop

1. `make brief UNIT=name` in your worktree prints the outcome, the files you may write, and the check that decides.
2. Read `docs/architecture.md`, then the files the brief names. The donor's source is `.work/src/mold`: read how it does the thing before you write.
3. Make the smallest change that turns something green. Run it, commit, repeat.
4. `make unit UNIT=name` runs the native checks and the unit's own check. Done means it exits 0.
5. `make regress` runs only the recorded passes and fails if one is lost.
6. `git fetch origin && git merge origin/main`, solve conflicts by keeping both sides' behavior, repeat steps 4 and 5, `sh dev/scope.sh name`, and push your branch `hill/name`.

## Commands

| Command | Use |
| --- | --- |
| `.work/tools/xsht check src tests` | types, in a second |
| `.work/tools/xsht test tests/PATH` | native tests |
| `make cases ONLY="ladder/13-archive donor/whole-archive @pack-gc"` | named cases, or all of a pack |
| `sh dev/lab.sh sh dev/lab/try.sh xld x86_64 tests/ladder/13-archive.sh` | one ladder rung, showing all output; `donor` in place of `xld` shows the right answer |
| `sh dev/lab.sh sh` | a shell in the lab, with clang, llvm tools, `/opt/donor/mold`, `/opt/donor/tests`, `/opt/sysroot`; the repository is `/xld` |
| `make score` | slow, for the coordinator: the whole score and what blocks the most cases |

After `make cases` or `make score`, each case's full output is under `.work/cases.tsv.d/` or `.work/score.tsv.d/`.

## Reading a failure

- `xld: error: unsupported: X`: X is the next thing to build.
- `malformed` on an object a compiler made: the reader is wrong, not the object.
- The link passes and the program crashes: compare `llvm-readelf -aW` and `llvm-objdump -dr` of xld's output with the donor's for the same objects. The first section whose contents differ in kind is the lead.
- `verify:` lines come from `dev/lab/verify.xsh`: the file breaks a rule of the format. Fix the output.
- A donor script fails on a `grep`: run the command by hand with the donor and with xld, and compare.

## Rules

- Never edit `dev/`, `conformance/`, or an existing file in `tests/ladder/`. They are the judge. If the judge is wrong, stop and report the evidence.
- No case names, file names of tests, or expected outputs in `src/`. No subprocess, no other linker, no built-in ELF inspection. `dev/purity.xsh` checks this.
- An option, section type or relocation that is not implemented is refused by name with `failure.unsupported`. Silently ignoring one is the worst defect here.
- The same inputs give the same bytes: no clock, randomness, path or map order in the output, unless the option asks for it.
- Nothing in an input file is trusted: check every offset, count and index. A runtime error is a defect, also on garbage.
- Files marked `+` in your brief are shared. Keep changes there small, put new code in new files, and leave files alone that another unit claims without a `+`.
- Tests state behavior: inputs and the bytes or failure expected. Commit them with the code.
- Code taken closely from the donor keeps its MIT notice at the top of the file.
- Comments: `##` on exported items, and constraints from outside the code. No narration.
- Commits: `type(scope): lowercase subject`, at most 72 characters, no final period. The body says why. No personal paths.
- After three failed attempts at one problem, write down what you saw, take another part of the unit, and report it.

## XSH notes

`.work/tools/xsht guide` is the language guide, and `.work/tools/xsht api` answers `module:bytes`, `method:Bytes.slice`, `method:Int.word_and`, `search:WORDS`. Look functions up; do not guess. What surprises people:

- No hex literals. Decimal, or octal as `0o777`.
- `match` arms go on separate lines. The catch-all is `else =>`. A match on a `Result` ends with `Err(_) =>`.
- Variant names in patterns are qualified by module: `request.Amd64 =>`. Payloads are positional: `object.InSection(index)`. Test a variant with `place is object.Common`.
- Loops: `for item in list`, `for index, item in list`, `for {key, value} in map`, `range(n)`.
- Lists append with `+=`: `parts += [piece]`. Build bytes as a list of parts and join once with `bytes.concat`; repeated `+` on bytes is quadratic.
- Records copy with changes: `{...section, size: 0}`. Record defaults must be literals.
- `?` passes on an error only of the function's own error type. Library errors, for example from `bytes.unpack_le`, need a `match` that turns them into a `LinkError`; `src/elf/fields.xsh` does this for integers.
- There is no `.contains()`: use `in`. Lists do not go in f-strings. A comprehension cannot take `for index, item`. Payloads in a pattern are written out: `Pair(_, _)`.
- A function or module cannot be named like a standard module: `group`, `global`, `archive`, `hash`, `syntax`. `dev/purity.xsh` also refuses words such as `run`, `process` and `module` as names.
- `1.word_shl(64)` fails at run time. An enum default in a record needs a `const`.
- Bit operations are methods: `a.word_and(b)`, `word_or`, and what `xsht api search:word_` lists. `Int` is signed 64-bit.
- `use src.elf.fields` binds `fields`. A module cannot have the name of a standard module (`elf`, `bytes`), nor a type the name of a built-in type.
- `pure` functions have no effects; `proc` may. Effects live only in `src/io/`, `src/link.xsh` and `src/main.xsh`.
- Never run `xsht fmt`.
