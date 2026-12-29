##! Chooses which shared libraries the output needs, and ranks their definitions against input files.
##! Donor: mold elf/passes.rs `remove_unneeded_dsos` and `mark_dsos_needed_by_dsos`.

use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.versioning
use src.resolve.select as selection
use src.version.names as symnames

const DSO_STRONG = 3
const DSO_WEAK = 4
const STV_INTERNAL = 1
const STV_HIDDEN = 2

pure exported(symbol: elfshared.Symbol) -> Bool {
  if symbol.undefined or symbol.hidden { return false }
  if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { return false }
  symbol.bind == abi.STB_GLOBAL or symbol.bind == abi.STB_WEAK
}

pure rank_of(symbol: elfshared.Symbol) -> Int {
  if symbol.bind == abi.STB_WEAK { DSO_WEAK } else { DSO_STRONG }
}

## The strongest definition of each name among libraries, for comparing against archive members.
export pure claims(libraries: List[inputs.DynamicInput]) -> Map[selection.LibraryClaim] {
  var found: Map[selection.LibraryClaim] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      if !exported(symbol) { continue }
      let rank = rank_of(symbol)
      var better = true
      if let Ok(old) = found.get(symbol.name) {
        better = rank < old.rank or (rank == old.rank and input.order < old.order)
      }
      if better { found[symbol.name] = selection.LibraryClaim(rank: rank, order: input.order) }
    }
  }
  found
}

## The shared libraries the output needs, in command-line order. A library named under `--as-needed` stays when an
## object refers to a symbol it defines, or when a needed library refers to it without listing it in DT_NEEDED so that
## the loader would not load it anyway.
export pure select_needed(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], marked: Map[Bool]? = null, prebuilt: versioning.ImportIndex? = null) -> List[inputs.DynamicInput] {
  if libraries.is_empty() { return [] }
  let import_index = prebuilt ?? versioning.import_index(libraries, objects)
  var reachable: List[Bool] = [!input.as_needed for input in libraries]
  for unit in objects {
    let table = unit.symbols
    let names = table.names
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag != object.PLACE_UNDEFINED and tag != object.PLACE_COMMON { continue }
      let name = names[index]
      if name in sites { continue }
      if let live = marked {
        let key = symnames.symbol_key_at(table, index)
        if key not in live { continue }
      }
      let resolved = versioning.resolve_import_indexed(import_index, name)
      if let target = resolved.library { reachable[target] = true }
    }
  }
  var listed: Map[Bool] = {}
  var queue: List[Int] = []
  for index, input in libraries {
    if reachable[index] {
      for name in input.library.needed { listed[name] = true }
      queue += [index]
    }
  }
  var head = 0
  while head < queue.len() {
    let index = queue[head]
    head += 1
    for symbol in libraries[index].library.symbols {
      if !symbol.undefined or symbol.bind == abi.STB_WEAK { continue }
      let reference = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
      if let target = versioning.resolve_import_indexed(import_index, reference).library {
        if reachable[target] { continue }
        if versioning.library_name(libraries[target]) in listed { continue }
        reachable[target] = true
        for name in libraries[target].library.needed { listed[name] = true }
        queue += [target]
      }
    }
  }
  var kept: List[inputs.DynamicInput] = []
  for index, input in libraries {
    if reachable[index] { kept += [input] }
  }
  kept
}
