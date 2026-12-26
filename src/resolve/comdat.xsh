##! Keeps one copy of every COMDAT group.

use src.contracts.abi
use src.contracts.object

type Found = {dropped: List[Bool], seen: Map[Bool]}

# Marks the members of every COMDAT group whose signature an earlier group, in this or an earlier object, already has.
# GCC -g3 names each header's .debug_macro group wm4.*; a compilation unit refers to every copy, so they all stay.
pure losers(unit: object.Object, earlier: Map[Bool]) -> Found {
  var dropped = [false for _ in unit.sections]
  var seen = earlier
  for group in unit.groups {
    if !group.comdat or group.signature.starts_with("wm4.") { continue }
    if seen.get(group.signature) ?? false {
      for member in group.members { dropped[member] = true }
      continue
    }
    seen[group.signature] = true
  }
  Found(dropped: dropped, seen: seen)
}

pure discarded_section(section: object.Section) -> object.Section {
  {...section, kind: abi.SHT_NULL, size: 0, data: b""}
}

# Debug sections and .eh_frame tolerate a reference to a section that is gone: it becomes a reference to the null symbol.
pure tolerant(section: object.Section) -> Bool {
  section.flags.word_and(abi.SHF_ALLOC) == 0 or section.name == ".eh_frame"
}

pure redirected(unit: object.Object, dropped: List[Bool], entry: object.Relocation) -> object.Relocation {
  match unit.symbols[entry.symbol].place {
    object.InSection(target) => if entry.symbol < unit.first_global and dropped[target] { {...entry, symbol: 0} } else { entry }
    else => entry
  }
}

pure undefined_if_dropped(unit: object.Object, dropped: List[Bool], index: Int) -> object.Symbol {
  let symbol = unit.symbols[index]
  match symbol.place {
    object.InSection(target) => if index >= unit.first_global and dropped[target] { {...symbol, bind: abi.STB_GLOBAL, place: object.Undefined} } else { symbol }
    else => symbol
  }
}

pure drop(unit: object.Object, dropped: List[Bool]) -> object.Object {
  var gone: List[Bool] = []
  var sections: List[object.Section] = []
  for index, section in unit.sections {
    let follows = (section.kind == abi.SHT_RELA or section.kind == abi.SHT_CREL) and section.info < dropped.len() and dropped[section.info]
    gone += [dropped[index] or follows or section.kind == abi.SHT_GROUP]
    sections += [if gone[index] { discarded_section(section) } else { section }]
  }
  let symbols = [undefined_if_dropped(unit, dropped, index) for index in range(unit.symbols.len())]
  let null_symbol = unit.symbols.len() > 0 and unit.symbols[0].place is object.Undefined
  var relocations: List[List[object.Relocation]] = []
  for index, entries in unit.relocations {
    if gone[index] {
      relocations += [[]]
    } else if null_symbol and tolerant(unit.sections[index]) {
      relocations += [[redirected(unit, dropped, entry) for entry in entries]]
    } else {
      relocations += [entries]
    }
  }
  {...unit, sections: sections, symbols: symbols, relocations: relocations}
}

## Keeps the first COMDAT group of each signature in input order and discards the rest. The members of a discarded group
## are discarded sections, and the global symbols defined in them become undefined, so they resolve to the kept copy.
## Every group section is discarded too, kept groups included: an executable has none.
## A local symbol in a discarded section stays; only relocations in debug sections and .eh_frame are redirected to the
## null symbol, and in a loaded section such a reference fails when the symbol's address is needed.
export pure deduplicate(objects: List[object.Object]) -> List[object.Object] {
  var seen: Map[Bool] = {}
  var result: List[object.Object] = []
  for unit in objects {
    let found = losers(unit, seen)
    seen = found.seen
    result += [if unit.groups.is_empty() { unit } else { drop(unit, found.dropped) }]
  }
  result
}
