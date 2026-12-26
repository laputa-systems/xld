##! Chooses the definition of every global name.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.version.names as symnames
use src.demangle.demangle as spelled

const STT_NOTYPE = 0
const STT_OBJECT = 1
const STT_FUNC = 2
const STT_COMMON = 5
const STT_TLS = 6
const STT_GNU_IFUNC = 10
const STV_INTERNAL = 1
const STV_HIDDEN = 2

## Resolves names across objects in input order. A strong definition beats a weak one; two strong ones are an error
## unless `allow_multiple`, which keeps the first. Common symbols define nothing here: the linker's object defines the
## ones no input does. Duplicate definitions are reported for every loser, in input order, in one failure.
## imports names the globals a shared library defines, which satisfy a reference without a definition in the objects.
export pure resolve(objects: List[object.Object], allow_multiple: Bool = false, imports: Map[Bool] = {}, demangle_enabled: Bool = true) -> Result[plan.Resolution, failure.LinkError] {
  var sites: Map[plan.Site] = {}
  var duplicates: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      let name = symnames.symbol_key(symbol)
      let known = sites.get(name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols[site.symbol]
        # `foo` and `foo@@V` of one object name one place; the suffixed entry carries the version.
        if site.object == object_index and earlier.place == symbol.place {
          if earlier.suffix == "" and symbol.suffix != "" {
            sites[name] = plan.Site(object: object_index, symbol: index)
          }
          continue
        }
        if symbol.bind == abi.STB_WEAK { continue }
        if earlier.bind != abi.STB_WEAK {
          if !allow_multiple {
            duplicates += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {spelled.shown(symbol.name, demangle_enabled, objects[site.object].is_rust)}"]
          }
          continue
        }
      }
      sites[name] = plan.Site(object: object_index, symbol: index)
    }
  }
  if !duplicates.is_empty() { return Err(failure.LinkError.Report(lines: duplicates)) }
  Ok(plan.Resolution(objects: objects, sites: sites, imports: imports))
}

## Every strong definition that loses to an earlier strong one, as the donor's `check_duplicate_symbols` names them.
export pure duplicates(objects: List[object.Object], demangle_enabled: Bool = true) -> List[Str] {
  var sites: Map[plan.Site] = {}
  var lines: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common or symbol.bind == abi.STB_WEAK { continue }
      let name = symnames.symbol_key(symbol)
      let known = sites.get(name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols[site.symbol]
        if site.object == object_index and earlier.place == symbol.place { continue }
        lines += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {spelled.shown(symbol.name, demangle_enabled, objects[site.object].is_rust)}"]
      } else {
        sites[name] = plan.Site(object: object_index, symbol: index)
      }
    }
  }
  lines
}

## One shared library symbol's name and type.
export type ForeignSymbol = {name: Str, kind: Int}
## A shared library file's symbol types for checking names defined with different kinds across files.
export type ForeignFile = {name: Str, symbols: List[ForeignSymbol]}

## One warning for every common symbol whose name another definition or larger common owns, as the donor reports them
## while allocating storage for the commons no real definition resolved.
export pure common_warnings(objects: List[object.Object], demangle_enabled: Bool = true) -> List[Str] {
  var owner: Map[Int] = {}
  var ranks: Map[Int] = {}
  var sizes: Map[Int] = {}
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined { continue }
      let common = symbol.place is object.Common
      let name = symnames.symbol_key(symbol)
      let rank = if common { 5 } else if symbol.bind == abi.STB_WEAK { 2 } else { 1 }
      if name not in owner {
        owner[name] = object_index
        ranks[name] = rank
        sizes[name] = symbol.size
        continue
      }
      let old_rank = ranks.get(name) ?? 99
      if rank < old_rank or (rank == old_rank and common and symbol.size > (sizes.get(name) ?? 0)) {
        owner[name] = object_index
        ranks[name] = rank
        sizes[name] = symbol.size
      }
    }
  }
  var lines: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if !(symbol.place is object.Common) { continue }
      let name = symnames.symbol_key(symbol)
      if (owner.get(name) ?? object_index) == object_index { continue }
      let source = owner.get(name) ?? object_index
      lines += [f"{unit.name}: multiple common symbols: {spelled.shown(symbol.name, demangle_enabled, objects[source].is_rust)}"]
    }
  }
  lines
}

pure canonical_kind(kind: Int) -> Int {
  if kind == STT_GNU_IFUNC { STT_FUNC } else if kind == STT_COMMON { STT_OBJECT } else { kind }
}

pure kind_text(kind: Int) -> Str {
  if kind == STT_NOTYPE { "STT_NOTYPE" } else if kind == STT_OBJECT { "STT_OBJECT" } else if kind == STT_FUNC { "STT_FUNC" } else if kind == 3 { "STT_SECTION" } else if kind == 4 { "STT_FILE" } else if kind == STT_COMMON { "STT_COMMON" } else if kind == STT_TLS { "STT_TLS" } else if kind == STT_GNU_IFUNC { "STT_GNU_IFUNC" } else { f"unknown st_type ({kind})" }
}

## One warning for every symbol entry whose type disagrees with the symbol's definition in another file. `foreign`
## carries the shared libraries' symbol types; sites holds the object definitions.
export pure type_mismatches(objects: List[object.Object], foreign: List[ForeignFile], sites: Map[plan.Site], demangle_enabled: Bool = true) -> List[Str] {
  var lines: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.kind == STT_NOTYPE { continue }
      let name = symnames.symbol_key(symbol)
      if let Ok(site) = sites.get(name) {
        if site.object == object_index { continue }
        let owner = objects[site.object].symbols[site.symbol]
        if owner.kind == STT_NOTYPE { continue }
        if canonical_kind(owner.kind) != canonical_kind(symbol.kind) {
          let shown = spelled.shown(symbol.name, demangle_enabled, objects[site.object].is_rust)
          lines += [f"symbol type mismatch: {shown}\n>>> defined in {objects[site.object].name} as {kind_text(owner.kind)}\n>>> defined in {unit.name} as {kind_text(symbol.kind)}"]
        }
        continue
      }
      for file in foreign {
        var found = false
        for other in file.symbols {
          if other.kind == STT_NOTYPE { continue }
          if other.name != name and symnames.key(other.name) != name { continue }
          if canonical_kind(other.kind) != canonical_kind(symbol.kind) {
            let shown = spelled.shown(symbol.name, demangle_enabled, unit.is_rust)
            lines += [f"symbol type mismatch: {shown}\n>>> defined in {file.name} as {kind_text(other.kind)}\n>>> defined in {unit.name} as {kind_text(symbol.kind)}"]
          }
          found = true
          break
        }
        if found { break }
      }
    }
  }
  for file in foreign {
    for symbol in file.symbols {
      if symbol.kind == STT_NOTYPE { continue }
      let name = symnames.key(symbol.name)
      if let Ok(site) = sites.get(name) {
        let owner = objects[site.object].symbols[site.symbol]
        if owner.kind == STT_NOTYPE { continue }
        if canonical_kind(owner.kind) != canonical_kind(symbol.kind) {
          let shown = spelled.shown(symbol.name, demangle_enabled, objects[site.object].is_rust)
          lines += [f"symbol type mismatch: {shown}\n>>> defined in {objects[site.object].name} as {kind_text(owner.kind)}\n>>> defined in {file.name} as {kind_text(symbol.kind)}"]
        }
      }
    }
  }
  lines
}

const VISIBILITY_INTERNAL = 1
const VISIBILITY_HIDDEN = 2
const VISIBILITY_PROTECTED = 3

pure visibility_rank(vis: Int) -> Int {
  if vis == VISIBILITY_HIDDEN { 1 } else if vis == VISIBILITY_PROTECTED { 2 } else { 3 }
}

pure canonical_visibility(vis: Int) -> Int {
  if vis == VISIBILITY_INTERNAL { VISIBILITY_HIDDEN } else { vis }
}

## Merges the visibility of each global name across the objects: the most restrictive one wins, and internal counts as
## hidden, as the donor's Symbol::merge_visibility does. Sites keep their indices; only visibility may change.
export pure merge_visibility(objects: List[object.Object]) -> List[object.Object] {
  var ranks: Map[Int] = {}
  var merged: Map[Int] = {}
  for unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      let vis = canonical_visibility(symbol.visibility)
      let rank = visibility_rank(vis)
      if rank < (ranks.get(symbol.name) ?? 4) {
        ranks[symbol.name] = rank
        merged[symbol.name] = vis
      }
    }
  }
  var result: List[object.Object] = []
  for unit in objects {
    var symbols = unit.symbols
    var changed = false
    for index in range(unit.first_global, symbols.len()) {
      let symbol = symbols[index]
      let vis = merged.get(symbol.name) ?? canonical_visibility(symbol.visibility)
      if vis != symbol.visibility {
        symbols[index] = {...symbol, visibility: vis}
        changed = true
      }
    }
    result += [if changed { {...unit, symbols: symbols} } else { unit }]
  }
  result
}

## The definition that symbol index of an object refers to, or null for a weak or allowed reference nothing defines,
## or a name a shared library supplies.
export pure definition(resolution: plan.Resolution, object_index: Int, index: Int, demangle_enabled: Bool = true) -> Result[plan.Site?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let symbol = unit.symbols[index]
  if index < unit.first_global { return Ok(plan.Site(object: object_index, symbol: index)) }
  let name = symnames.symbol_key(symbol)
  if let Ok(site) = resolution.sites.get(name) { return Ok(site) }
  if symbol.bind == abi.STB_WEAK or resolution.allow_undefined or name in resolution.imports { return Ok(null) }
  let shown = spelled.shown(symnames.base(name), demangle_enabled, unit.is_rust)
  Err(failure.LinkError.Undefined(symbol: shown, input: unit.name, message: f"undefined symbol: {shown}: referenced by {unit.name}"))
}
