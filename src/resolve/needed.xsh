##! Chooses which shared libraries the output needs, and ranks their definitions against input files.
##! Donor: mold elf/passes.rs `remove_unneeded_dsos` and `mark_dsos_needed_by_dsos`.

use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.elf.shared as elfshared
use src.io.inputs
use src.resolve.select as selection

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

# The library that defines each name with the best rank, then the earliest position.
pure owners(libraries: List[inputs.DynamicInput]) -> Map[Int] {
  var found: Map[Int] = {}
  var ranks: Map[Int] = {}
  var orders: Map[Int] = {}
  for index, input in libraries {
    for symbol in input.library.symbols {
      if !exported(symbol) { continue }
      let rank = rank_of(symbol)
      var better = true
      if let Ok(old_rank) = ranks.get(symbol.name) {
        let old_order = orders.get(symbol.name) ?? 0
        better = rank < old_rank or (rank == old_rank and input.order < old_order)
      }
      if better {
        found[symbol.name] = index
        ranks[symbol.name] = rank
        orders[symbol.name] = input.order
      }
    }
  }
  found
}

## The shared libraries the output needs, in command-line order. A library named under `--as-needed` stays when an
## object refers to a symbol it defines, or when a needed library refers to it without listing it in DT_NEEDED so that
## the loader would not load it anyway.
export pure select_needed(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput]) -> List[inputs.DynamicInput] {
  let owner = owners(libraries)
  var reachable: List[Bool] = [!input.as_needed for input in libraries]
  for unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if !(symbol.place is object.Undefined) and !(symbol.place is object.Common) { continue }
      if symbol.name in sites { continue }
      if let Ok(target) = owner.get(symbol.name) { reachable[target] = true }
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
      if let Ok(target) = owner.get(symbol.name) {
        if reachable[target] { continue }
        if inputs.needed_name(libraries[target]) in listed { continue }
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
