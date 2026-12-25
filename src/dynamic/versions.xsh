##! The symbol version tables of a dynamic output: `.gnu.version`, `.gnu.version_r` and `.gnu.version_d`.
##! Indices, order and record layout follow the donor's versym, verneed and verdef chunks (MIT, mold).
##!
##! Two steps, because `.dynstr` offsets depend on the strings these tables need: `plan` decides every version
##! index and lists the strings; the caller places them in `.dynstr`; `encode` writes the bytes given the offsets.

use src.contracts.failure
use src.dynamic.hash as tables

const VER_LOCAL = 0
const VER_GLOBAL = 1
const HIDDEN = 32768
const LAST_INDEX = 32767
const FLAG_BASE = 1
const VERDEF_SIZE = 20
const VERDAUX_SIZE = 8
const VERNEED_SIZE = 16
const VERNAUX_SIZE = 16
const RELR_GUARD = "GLIBC_ABI_DT_RELR"

## What one dynamic symbol is, as far as versions go.
## `Undef`: undefined and unversioned (index 0). `Plain`: defined and unversioned (index 1).
## `Defined(version, hidden)`: defined with a version of this output, one of `Request.definitions`; hidden sets the
## hidden bit, as for `foo@V` and for names a version script gives `local:`-style hiding.
## `Needed(library, version, index)`: bound to `version` of the shared library with this soname; `index` is the
## version's index in that library's own `.gnu.version_d` (2 or more), which orders the entries of one library.
export enum Binding {
  Undef,
  Plain,
  Defined(Str, Bool),
  Needed(Str, Str, Int),
}

## The tables' input. `symbols` are the dynamic symbols after the null symbol, in `.dynsym` order.
## `definitions` are the versions this output defines, in index order from 2; the base entry named `soname` takes
## index 1 and exists only when `definitions` is not empty. `guarded` lists sonames of libraries that get the
## dummy version `GLIBC_ABI_DT_RELR` first, as the donor does for `-z pack-relative-relocs` against glibc.
export type Request = {
  soname: Str,
  definitions: List[Str],
  guarded: List[Str],
  symbols: List[Binding],
}

## One version a library is needed for, with the index the output gives it.
export type Aux = {name: Str, index: Int}

## One library with the versions needed from it, in output order.
export type Need = {library: Str, auxes: List[Aux]}

## The decided tables: every index, and the strings `.dynstr` must hold.
## `versym` has one entry per dynamic symbol including the null symbol; it is empty when the output has neither
## verdef nor verneed records, and then `.gnu.version` is not emitted.
export type Plan = {
  versym: List[Int],
  defs: List[Str],
  needs: List[Need],
  strings: List[Str],
}

## The three sections and what the dynamic table counts.
export type Tables = {
  versym: Bytes,
  verneed: Bytes,
  verdef: Bytes,
  verneed_count: Int,
  verdef_count: Int,
  strings: List[Str],
}

type Entry = {position: Int, library: Str, version: Str, index: Int}

pure refuse(message: Str) -> failure.LinkError {
  failure.malformed("symbol versions", message)
}

pure too_many() -> failure.LinkError {
  failure.LinkError.Limit(limit: "symbol versions", message: "too many symbol versions: the limit is 32767")
}

pure pack(value: Int, width: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.pack_le(value, width) {
    Ok(b) => Ok(b)
    Err(_) => Err(failure.LinkError.Limit(limit: "symbol versions", message: f"value {value} does not fit in {width} bytes"))
  }
}

pure add_string(strings: List[Str], seen: Map[Int], name: Str) -> List[Str] {
  if name in seen { strings } else { strings + [name] }
}

## Decides the index of every dynamic symbol and every version, and lists the strings the tables use.
export pure plan(request: Request) -> Result[Plan, failure.LinkError] {
  let defined = request.definitions.len() > 0
  var by_name: Map[Int] = {}
  for i, name in request.definitions {
    if name in by_name { return Err(refuse(f"version {name} is defined twice")) }
    by_name[name] = i + 2
  }
  let used = request.definitions.len() + 1
  if used > LAST_INDEX { return Err(too_many()) }
  var versym: List[Int] = [VER_LOCAL]
  var entries: List[Entry] = []
  for i, binding in request.symbols {
    match binding {
      Undef => versym += [VER_LOCAL]
      Plain => versym += [VER_GLOBAL]
      Defined(version, hidden) => {
        guard let index = by_name.get(version) else {
          return Err(refuse(f"symbol {i + 1} is bound to version {version}, which this output does not define"))
        }
        versym += [if hidden { index.word_or(HIDDEN) } else { index }]
      }
      Needed(library, version, index) => {
        if index < 2 or index > LAST_INDEX {
          return Err(refuse(f"version {version} of {library} has index {index}, expected 2 to {LAST_INDEX}"))
        }
        versym += [VER_GLOBAL]
        entries += [Entry(position: i + 1, library: library, version: version, index: index)]
      }
    }
  }
  # Both sorts are stable: by library, then by the library's own version index, then by symbol position.
  let by_index = entries |> sort-by .index
  let ordered = by_index |> sort-by .library
  var needs: List[Need] = []
  var next = used
  var named: Map[Int] = {}
  var previous: Entry? = null
  for entry in ordered {
    let key = f"{entry.library.byte_len()}:{entry.library}{entry.version}"
    if key in named and named[key] != entry.index {
      return Err(refuse(f"version {entry.version} of {entry.library} has two indices, {named[key]} and {entry.index}"))
    }
    named[key] = entry.index
    var same_library = false
    var same_version = false
    if previous != null {
      same_library = previous.library == entry.library
      same_version = same_library and previous.index == entry.index
      if same_version and previous.version != entry.version {
        return Err(refuse(f"{entry.library} has index {entry.index} for both {previous.version} and {entry.version}"))
      }
    }
    if !same_library {
      var auxes: List[Aux] = []
      if entry.library in request.guarded {
        next += 1
        if next > LAST_INDEX { return Err(too_many()) }
        auxes += [Aux(name: RELR_GUARD, index: next)]
      }
      needs += [Need(library: entry.library, auxes: auxes)]
    }
    if !same_version {
      next += 1
      if next > LAST_INDEX { return Err(too_many()) }
      let last = needs.len() - 1
      needs[last] = Need(library: needs[last].library, auxes: needs[last].auxes + [Aux(name: entry.version, index: next)])
    }
    versym[entry.position] = next
    previous = entry
  }
  var defs: List[Str] = []
  if defined { defs = [request.soname] + request.definitions }
  var strings: List[Str] = []
  var seen: Map[Int] = {}
  for name in defs {
    strings = add_string(strings, seen, name)
    seen[name] = 1
  }
  for need in needs {
    strings = add_string(strings, seen, need.library)
    seen[need.library] = 1
    for aux in need.auxes {
      strings = add_string(strings, seen, aux.name)
      seen[aux.name] = 1
    }
  }
  if !defined and needs.len() == 0 { versym = [] }
  Ok(Plan(versym: versym, defs: defs, needs: needs, strings: strings))
}

pure offset_of(offsets: Map[Int], name: Str) -> Result[Int, failure.LinkError] {
  guard let at = offsets.get(name) else { return Err(refuse(f"no .dynstr offset for {name}")) }
  Ok(at)
}

pure encode_verdef(plan: Plan, offsets: Map[Int]) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  let count = plan.defs.len()
  for i, name in plan.defs {
    let next = if i + 1 == count { 0 } else { VERDEF_SIZE + VERDAUX_SIZE }
    parts += [
      pack(1, 2)?, pack(if i == 0 { FLAG_BASE } else { 0 }, 2)?, pack(i + 1, 2)?, pack(1, 2)?,
      pack(tables.sysv_of(name), 4)?, pack(VERDEF_SIZE, 4)?, pack(next, 4)?,
      pack(offset_of(offsets, name)?, 4)?, pack(0, 4)?,
    ]
  }
  Ok(bytes.concat(parts))
}

pure encode_verneed(plan: Plan, offsets: Map[Int]) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  let count = plan.needs.len()
  for i, need in plan.needs {
    let n = need.auxes.len()
    let next = if i + 1 == count { 0 } else { VERNEED_SIZE + n * VERNAUX_SIZE }
    parts += [
      pack(1, 2)?, pack(n, 2)?, pack(offset_of(offsets, need.library)?, 4)?,
      pack(VERNEED_SIZE, 4)?, pack(next, 4)?,
    ]
    for j, aux in need.auxes {
      parts += [
        pack(tables.sysv_of(aux.name), 4)?, pack(0, 2)?, pack(aux.index, 2)?,
        pack(offset_of(offsets, aux.name)?, 4)?, pack(if j + 1 == n { 0 } else { VERNAUX_SIZE }, 4)?,
      ]
    }
  }
  Ok(bytes.concat(parts))
}

## Writes the three sections. `offsets` maps each string of `plan.strings` to its offset in `.dynstr`;
## a missing string is refused.
export pure encode(plan: Plan, offsets: Map[Int]) -> Result[Tables, failure.LinkError] {
  var words: List[Bytes] = []
  for v in plan.versym { words += [pack(v, 2)?] }
  Ok(Tables(
    versym: bytes.concat(words),
    verneed: encode_verneed(plan, offsets)?,
    verdef: encode_verdef(plan, offsets)?,
    verneed_count: plan.needs.len(),
    verdef_count: plan.defs.len(),
    strings: plan.strings,
  ))
}
