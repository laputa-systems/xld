##! Chooses which archive members join the link, from the inputs in command-line order.
##! Donor: mold elf/passes.rs `mark_live_objects` and `symbol_rank_from_fields`.
##!
##! Plain objects and whole-archive members are live. A member of any other archive, and an object between
##! `--start-lib` and `--end-lib`, joins when a live file needs a name only it can best define. Which file defines a name
##! is decided once from the starting set, not from command-line order, so `--start-group` and `--end-group` change
##! nothing here. The chosen files keep their command-line order. A member that is never chosen is parsed only when the
##! archive's symbol index lists a name that a live file needs.

use src.archive.reader
use src.contracts.abi
use src.contracts.failure
use src.contracts.object as contract
use src.contracts.request
use src.elf.object as elf_object
use src.resolve.unresolved

## One input file as read, in command-line order. `external` holds the files a thin archive's members name, by member name.
## `whole` is `--whole-archive` at the file. `lazy` is a position between `--start-lib` and `--end-lib`.
## `order` is its position among the input files, which ranks a library's definition against an archive member.
export type Source = {name: Str, data: Bytes, whole: Bool = false, lazy: Bool = false, external: Map[Bytes] = {}, order: Int = 0}

# One candidate file: an object, or a member of an archive.
type Candidate = {label: Str, data: Bytes, live: Bool, order: Int = 0}

## The rank and input position of the best library definition of a name. Lower rank is stronger: 3 for a global,
## 4 for a weak definition, as an archive member's.
export type LibraryClaim = {rank: Int, order: Int}

# Worse than every real rank.
const NONE = 99
const LIVE_STRONG = 1
const LIVE_WEAK = 2
const LIVE_COMMON = 5
const MEMBER_STRONG = 3
const MEMBER_WEAK = 4
const MEMBER_COMMON = 6

pure is_archive(data: Bytes) -> Bool {
  data.starts_with(b"!<arch>\n") or data.starts_with(b"!<thin>\n")
}

# How strongly a symbol of a file claims its name; lower is stronger. Null when it defines nothing.
pure rank_of(unit: contract.Object, index: Int, live: Bool) -> Int? {
  let table = unit.symbols
  let tag = contract.symbol_place_tag(table, index)
  if tag == contract.PLACE_UNDEFINED { return null }
  if tag == contract.PLACE_COMMON { return if live { LIVE_COMMON } else { MEMBER_COMMON } }
  let bind = contract.symbol_bind(table, index)
  if bind == abi.STB_WEAK { return if live { LIVE_WEAK } else { MEMBER_WEAK } }
  if live { LIVE_STRONG } else { MEMBER_STRONG }
}

# The best rank at which a member defines the name, or NONE.
pure member_rank(unit: contract.Object, name: Str) -> Int {
  var best = NONE
  let table = unit.symbols
  for index in range(unit.first_global, contract.symbol_count(table)) {
    if table.names[index] != name { continue }
    let rank = rank_of(unit, index, false)
    if rank != null and rank < best { best = rank }
  }
  best
}

# Rewrites the name of an undefined reference as `--wrap` asks: `__real_X` to `X` when X is wrapped, and `X` to
# `__wrap_X`. Definitions keep their names.
pure wrapped(name: Str, wrap: List[Str]) -> Str {
  if name.starts_with("__real_") {
    let real = name.byte_slice(7)
    if real in wrap { return real }
  }
  if name in wrap { return "__wrap_" + name }
  name
}

pure wrap_object(unit: contract.Object, wrap: List[Str]) -> contract.Object {
  if wrap.is_empty() { return unit }
  let table = unit.symbols
  var names = table.names
  var changed = false
  for index in range(unit.first_global, contract.symbol_count(table)) {
    let tag = contract.symbol_place_tag(table, index)
    if tag != contract.PLACE_UNDEFINED { continue }
    let renamed = wrapped(names[index], wrap)
    if renamed != names[index] {
      names[index] = renamed
      changed = true
    }
  }
  if !changed { unit } else { {...unit, symbols: {...table, names: names}} }
}

pure object_of(units: List[Candidate], parsed: Map[contract.Object], at: Int, limits: request.Limits, wrap: List[Str]) -> Result[contract.Object, failure.LinkError] {
  if let Ok(found) = parsed.get(f"{at}") { return Ok(found) }
  parse_candidate(units[at], limits, wrap)
}

# The global names a file defines.
pure defined_names(unit: contract.Object) -> List[Str] {
  let table = unit.symbols
  var names: List[Str] = []
  for index in range(unit.first_global, contract.symbol_count(table)) {
    let tag = contract.symbol_place_tag(table, index)
    if tag == contract.PLACE_UNDEFINED { continue }
    names += [table.names[index]]
  }
  names
}

pure contract_parse(unit: Candidate, limits: request.Limits) -> Result[contract.Object, failure.LinkError] {
  elf_object.parse(unit.label, unit.data, limits)
}

pure parse_candidate(unit: Candidate, limits: request.Limits, wrap: List[Str]) -> Result[contract.Object, failure.LinkError] {
  Ok(wrap_object(contract_parse(unit, limits)?, wrap))
}

# The command line as a live file: it refers to `referenced` and defines `defined`, so that members pull for the one and
# stay out for the other. It is never one of the chosen files.
pure command_line(referenced: List[Str], defined: List[Str]) -> contract.Object {
  var symbols = [contract.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: contract.Undefined) for name in referenced]
  symbols += [contract.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: contract.Absolute) for name in defined]
  contract.Object(name: "<command line>", machine: request.Amd64, sections: [], symbols: contract.columns_of_symbols(symbols), first_global: 0, relocations: [])
}

## The objects the link uses, in command-line order, each archive member named `archive(member)`, and whether each
## was live before any archive member was pulled.
export type Selection = {objects: List[contract.Object], roots: List[Bool]}

# The directory part of a path, or empty.
pure parent(path: Str) -> Str {
  var at = path.byte_len() - 1
  while at >= 0 {
    if path.byte_at(at) == 47 {
      if at == 0 { return "/" }
      return path.byte_slice(0, at)
    }
    at -= 1
  }
  ""
}

## How an archive member is named inside its archive: a thin archive member is the file it names, next to the
## archive.
export pure member_display(source: Str, data: Bytes, name: Str) -> Str {
  if !data.starts_with(b"!<thin>\n") or name.starts_with("/") { return name }
  let base = parent(source)
  if base == "" { return name }
  if base == "/" { return "/" + name }
  f"{base}/{name}"
}

## How an archive member is labelled: `archive(member)`.
export pure archive_label(source: Str, data: Bytes, name: Str) -> Str {
  f"{source}({member_display(source, data, name)})"
}

## Returns the objects the link uses, in command-line order, each archive member named `archive(member)`.
export pure select(sources: List[Source], limits: request.Limits) -> Result[List[contract.Object], failure.LinkError] {
  select_with(sources, [], [], limits)
}

## Like `select`, for a command line that refers to the names `referenced` (`-u`, `--require-defined`) and defines the
## names `defined` (`--defsym`). `wrap` renames undefined references as `--wrap` does, including the ones that pull
## members. `globs` (`--undefined-glob`) makes every member with a matching defined name wanted, as a command-line
## reference does.
export pure select_with(sources: List[Source], referenced: List[Str], defined: List[Str], limits: request.Limits, wrap: List[Str] = [], globs: List[Str] = [], library_claims: Map[LibraryClaim] = {}) -> Result[List[contract.Object], failure.LinkError] {
  Ok(select_with_roots(sources, referenced, defined, limits, wrap, globs, library_claims)?.objects)
}

## Like `select_with`, and also says which chosen objects were live before extraction. An archive member is not pulled
## when an earlier library already defines the name as strongly; a library that a later archive member beats stays
## unused, which is the `--as-needed` decision's.
export pure select_with_roots(sources: List[Source], referenced: List[Str], defined: List[Str], limits: request.Limits, wrap: List[Str] = [], globs: List[Str] = [], library_claims: Map[LibraryClaim] = {}) -> Result[Selection, failure.LinkError] {
  let compiled_globs = unresolved.globs(globs)?
  var units: List[Candidate] = []
  var providers: Map[List[Int]] = {}
  var parsed: Map[contract.Object] = {}
  for source in sources {
    if !is_archive(source.data) {
      let at = units.len()
      units += [Candidate(label: source.name, data: source.data, live: !source.lazy, order: source.order)]
      if source.lazy {
        let found = parse_candidate(units[at], limits, wrap)?
        parsed[f"{at}"] = found
        for name in defined_names(found) { providers[name] = (providers.get(name) ?? []) + [at] }
      }
      continue
    }
    let members = reader.members(source.name, source.data)?
    let first = units.len()
    var by_offset: Map[Int] = {}
    for member in members {
      var data = member.data
      if member.external {
        match source.external.get(member.name) {
          Ok(read) => data = read
          Err(_) => { return Err(failure.LinkError.Io(path: member.name, message: f"cannot open {member.name}: not read for the thin archive {source.name}")) }
        }
      }
      by_offset[f"{member.offset}"] = units.len()
      units += [Candidate(label: archive_label(source.name, source.data, member.name), data: data, live: source.whole, order: source.order)]
    }
    if source.whole { continue }
    let listed = reader.symbol_index(source.name, source.data)?
    if listed != null {
      for entry in listed {
        match by_offset.get(f"{entry.member_offset}") {
          Ok(at) => providers[entry.symbol] = (providers.get(entry.symbol) ?? []) + [at]
          Err(_) => { return Err(failure.malformed(source.name, "a symbol index offset is not a member")) }
        }
      }
    } else {
      for at in range(first, units.len()) {
        let found = parse_candidate(units[at], limits, wrap)?
        parsed[f"{at}"] = found
        for name in defined_names(found) { providers[name] = (providers.get(name) ?? []) + [at] }
      }
    }
  }

  var all_referenced = referenced
  if !compiled_globs.is_empty() {
    for {key: name, value: holders} in providers {
      if unresolved.matches(compiled_globs, name) and name not in all_referenced { all_referenced += [name] }
    }
  }

  # The best claim of a live file on each name, and the files to start from.
  var claims: Map[Int] = {}
  var queue: List[Int] = []
  var selected: Map[Bool] = {}
  var command = -1
  if !all_referenced.is_empty() or !defined.is_empty() {
    command = units.len()
    units += [Candidate(label: "<command line>", data: b"", live: true)]
    parsed[f"{command}"] = command_line(all_referenced, defined)
  }
  for at in range(units.len()) {
    if !units[at].live { continue }
    let found = object_of(units, parsed, at, limits, wrap)?
    parsed[f"{at}"] = found
    selected[f"{at}"] = true
    queue += [at]
    let table = found.symbols
    for index in range(found.first_global, contract.symbol_count(table)) {
      let name = table.names[index]
      let rank = rank_of(found, index, true)
      if rank != null {
        let rank_value = rank ?? NONE
        let held = claims.get(name) ?? NONE
        if rank_value < held { claims[name] = rank_value }
      }
    }
  }

  var head = 0
  while head < queue.len() {
    let found = object_of(units, parsed, queue[head], limits, wrap)?
    head += 1
    let table = found.symbols
    let names = table.names
    for index in range(found.first_global, contract.symbol_count(table)) {
      let tag = contract.symbol_place_tag(table, index)
      let name = names[index]
      # A weak reference pulls nothing. A common one pulls a member that defines the name outright.
      if tag != contract.PLACE_COMMON {
        if tag != contract.PLACE_UNDEFINED { continue }
        let bind = contract.symbol_bind(table, index)
        if bind == abi.STB_WEAK { continue }
      }
      let held = claims.get(name) ?? NONE
      if held <= LIVE_WEAK { continue }
      var best = NONE
      var winner = -1
      for at in (providers.get(name) ?? []) |> sort() {
        let candidate = object_of(units, parsed, at, limits, wrap)?
        parsed[f"{at}"] = candidate
        let rank = member_rank(candidate, name)
        if rank < best {
          best = rank
          winner = at
        }
      }
      if winner >= 0 and best < held and f"{winner}" not in selected {
        var beaten = false
        if let Ok(library) = library_claims.get(name) {
          beaten = library.rank < best or (library.rank == best and library.order < units[winner].order)
        }
        if !beaten {
          selected[f"{winner}"] = true
          queue += [winner]
        }
      }
    }
  }
  var chosen: List[contract.Object] = []
  var roots: List[Bool] = []
  for at in range(units.len()) {
    if at != command and f"{at}" in selected {
      chosen += [object_of(units, parsed, at, limits, wrap)?]
      roots += [units[at].live]
    }
  }
  Ok(Selection(objects: chosen, roots: roots))
}
