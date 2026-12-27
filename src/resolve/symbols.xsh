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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON { continue }
      let name = symnames.symbol_key_at(table, index)
      let known = sites.get(name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols
        # `foo` and `foo@@V` of one object name one place; the suffixed entry carries the version.
        if site.object == object_index {
          let same = object.symbol_same_place(earlier, site.symbol, table, index)
          if same {
            let earlier_suffix = object.symbol_suffix(earlier, site.symbol)
            if earlier_suffix == "" {
              let suffix = object.symbol_suffix(table, index)
              if suffix != "" { sites[name] = plan.Site(object: object_index, symbol: index) }
            }
            continue
          }
        }
        let bind = object.symbol_bind(table, index)
        if bind == abi.STB_WEAK { continue }
        let earlier_bind = object.symbol_bind(earlier, site.symbol)
        if earlier_bind != abi.STB_WEAK {
          if !allow_multiple {
            duplicates += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {spelled.shown(table.names[index], demangle_enabled, objects[site.object].is_rust)}"]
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON { continue }
      let bind = object.symbol_bind(table, index)
      if bind == abi.STB_WEAK { continue }
      let name = symnames.symbol_key_at(table, index)
      let known = sites.get(name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols
        if site.object == object_index {
          let same = object.symbol_same_place(earlier, site.symbol, table, index)
          if same { continue }
        }
        lines += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {spelled.shown(table.names[index], demangle_enabled, objects[site.object].is_rust)}"]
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
    let table = unit.symbols
    let sizes_column = table.sizes
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED { continue }
      let common = tag == object.PLACE_COMMON
      let name = symnames.symbol_key_at(table, index)
      var rank = 1
      if common {
        rank = 5
      } else {
        let bind = object.symbol_bind(table, index)
        if bind == abi.STB_WEAK { rank = 2 }
      }
      let size = sizes_column[index]
      if name not in owner {
        owner[name] = object_index
        ranks[name] = rank
        sizes[name] = size
        continue
      }
      let old_rank = ranks.get(name) ?? 99
      if rank < old_rank {
        owner[name] = object_index
        ranks[name] = rank
        sizes[name] = size
      } else if rank == old_rank and common {
        let old_size = sizes.get(name) ?? 0
        if size > old_size {
          owner[name] = object_index
          ranks[name] = rank
          sizes[name] = size
        }
      }
    }
  }
  var lines: List[Str] = []
  for object_index, unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag != object.PLACE_COMMON { continue }
      let name = symnames.symbol_key_at(table, index)
      if (owner.get(name) ?? object_index) == object_index { continue }
      let source = owner.get(name) ?? object_index
      lines += [f"{unit.name}: multiple common symbols: {spelled.shown(table.names[index], demangle_enabled, objects[source].is_rust)}"]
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let kind = object.symbol_kind(table, index)
      if kind == STT_NOTYPE { continue }
      let name = symnames.symbol_key_at(table, index)
      if let Ok(site) = sites.get(name) {
        if site.object == object_index { continue }
        let owner_table = objects[site.object].symbols
        let owner_kind = object.symbol_kind(owner_table, site.symbol)
        if owner_kind == STT_NOTYPE { continue }
        if canonical_kind(owner_kind) != canonical_kind(kind) {
          let shown = spelled.shown(table.names[index], demangle_enabled, objects[site.object].is_rust)
          lines += [f"symbol type mismatch: {shown}\n>>> defined in {objects[site.object].name} as {kind_text(owner_kind)}\n>>> defined in {unit.name} as {kind_text(kind)}"]
        }
        continue
      }
      for file in foreign {
        var found = false
        for other in file.symbols {
          if other.kind == STT_NOTYPE { continue }
          if other.name != name and symnames.key(other.name) != name { continue }
          if canonical_kind(other.kind) != canonical_kind(kind) {
            let shown = spelled.shown(table.names[index], demangle_enabled, unit.is_rust)
            lines += [f"symbol type mismatch: {shown}\n>>> defined in {file.name} as {kind_text(other.kind)}\n>>> defined in {unit.name} as {kind_text(kind)}"]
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
        let owner_table = objects[site.object].symbols
        let owner_kind = object.symbol_kind(owner_table, site.symbol)
        if owner_kind == STT_NOTYPE { continue }
        if canonical_kind(owner_kind) != canonical_kind(symbol.kind) {
          let shown = spelled.shown(symbol.name, demangle_enabled, objects[site.object].is_rust)
          lines += [f"symbol type mismatch: {shown}\n>>> defined in {objects[site.object].name} as {kind_text(owner_kind)}\n>>> defined in {file.name} as {kind_text(symbol.kind)}"]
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let old_visibility = object.symbol_visibility(table, index)
      let vis = canonical_visibility(old_visibility)
      let rank = visibility_rank(vis)
      let name = table.names[index]
      let held = ranks.get(name) ?? 4
      if rank < held {
        ranks[name] = rank
        merged[name] = vis
      }
    }
  }
  var result: List[object.Object] = []
  for unit in objects {
    let table = unit.symbols
    var edits: List[object.SymbolEdit] = []
    for index in range(unit.first_global, object.symbol_count(table)) {
      let old = object.symbol_visibility(table, index)
      let vis = merged.get(table.names[index]) ?? canonical_visibility(old)
      if vis != old {
        edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(table, index), visibility: vis})]
      }
    }
    result += [if edits.is_empty() { unit } else { {...unit, symbols: object.update_symbols(table, edits)} }]
  }
  result
}

## The definition that symbol index of an object refers to, or null for a weak or allowed reference nothing defines,
## or a name a shared library supplies.
export pure definition(resolution: plan.Resolution, object_index: Int, index: Int, demangle_enabled: Bool = true) -> Result[plan.Site?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let table = unit.symbols
  if index < unit.first_global { return Ok(plan.Site(object: object_index, symbol: index)) }
  let name = symnames.symbol_key_at(table, index)
  let found = resolution.sites.get(name)
  if let Ok(site) = found { return Ok(site) }
  let bind = object.symbol_bind(table, index)
  if bind == abi.STB_WEAK { return Ok(null) }
  if resolution.allow_undefined { return Ok(null) }
  if name in resolution.imports { return Ok(null) }
  let shown = spelled.shown(symnames.base(name), demangle_enabled, unit.is_rust)
  Err(failure.LinkError.Undefined(symbol: shown, input: unit.name, message: f"undefined symbol: {shown}: referenced by {unit.name}"))
}
