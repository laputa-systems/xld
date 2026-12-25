##! Chooses the definition of every global name.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan

## Resolves names across objects in input order. A strong definition beats a weak one; two strong ones are an error
## unless `allow_multiple`, which keeps the first. Common symbols define nothing here: the linker's object defines the
## ones no input does. Duplicate definitions are reported for every loser, in input order, in one failure.
## imports names the globals a shared library defines, which satisfy a reference without a definition in the objects.
export pure resolve(objects: List[object.Object], allow_multiple: Bool = false, imports: Map[Bool] = {}) -> Result[plan.Resolution, failure.LinkError] {
  var sites: Map[plan.Site] = {}
  var duplicates: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      let known = sites.get(symbol.name)
      if let Ok(site) = known {
        let earlier = objects[site.object].symbols[site.symbol]
        if symbol.bind == abi.STB_WEAK { continue }
        if earlier.bind != abi.STB_WEAK {
          if !allow_multiple {
            duplicates += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {symbol.name}"]
          }
          continue
        }
      }
      sites[symbol.name] = plan.Site(object: object_index, symbol: index)
    }
  }
  if !duplicates.is_empty() { return Err(failure.LinkError.Report(lines: duplicates)) }
  Ok(plan.Resolution(objects: objects, sites: sites, imports: imports))
}

## Every strong definition that loses to an earlier strong one, as the donor's `check_duplicate_symbols` names them.
export pure duplicates(objects: List[object.Object]) -> List[Str] {
  var sites: Map[plan.Site] = {}
  var lines: List[Str] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common or symbol.bind == abi.STB_WEAK { continue }
      let known = sites.get(symbol.name)
      if let Ok(site) = known {
        lines += [f"duplicate symbol: {unit.name}: {objects[site.object].name}: {symbol.name}"]
      } else {
        sites[symbol.name] = plan.Site(object: object_index, symbol: index)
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

# The definition that symbol index of an object refers to, or null for a weak or allowed reference nothing defines,
## or a name a shared library supplies.
export pure definition(resolution: plan.Resolution, object_index: Int, index: Int) -> Result[plan.Site?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let symbol = unit.symbols[index]
  if index < unit.first_global { return Ok(plan.Site(object: object_index, symbol: index)) }
  if let Ok(site) = resolution.sites.get(symbol.name) { return Ok(site) }
  if symbol.bind == abi.STB_WEAK or resolution.allow_undefined or symbol.name in resolution.imports { return Ok(null) }
  Err(failure.LinkError.Undefined(symbol: symbol.name, input: unit.name, message: f"undefined symbol: {symbol.name}: referenced by {unit.name}"))
}
