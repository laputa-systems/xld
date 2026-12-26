##! Keeps one copy of every COMDAT group.

use src.contracts.abi
use src.contracts.object

const IGNORED_LINKONCE = [".gnu.linkonce.t.__x86.get_pc_thunk.bx", ".gnu.linkonce.t.__i686.get_pc_thunk.bx", ".gnu.linkonce.d.DW.ref.__gxx_personality_v0"]

type Found = {dropped: List[Bool], seen: Map[Int], owners: List[Int]}

# Marks the members of every COMDAT group whose signature an earlier group, in this or an earlier object, already has.
# GCC -g3 names each header's .debug_macro group wm4.*; a compilation unit refers to every copy, so they all stay.
pure losers(unit: object.Object, earlier: Map[Int], object_index: Int) -> Found {
  var dropped = [false for _ in unit.sections]
  var owners = [-1 for _ in unit.sections]
  var seen = earlier
  for group in unit.groups {
    if !group.comdat or group.signature.starts_with("wm4.") { continue }
    if group.signature in seen {
      let owner = seen.get(group.signature) ?? object_index
      for member in group.members {
        dropped[member] = true
        owners[member] = owner
      }
      continue
    }
    seen[group.signature] = object_index
  }
  Found(dropped: dropped, seen: seen, owners: owners)
}

pure discarded_section(section: object.Section) -> object.Section {
  {...section, kind: abi.SHT_NULL, size: 0, data: b""}
}

# Debug sections and .eh_frame tolerate a reference to a section that is gone: it becomes a reference to the null symbol.
pure tolerant(section: object.Section) -> Bool {
  section.flags.word_and(abi.SHF_ALLOC) == 0 or section.name == ".eh_frame"
}

pure drop(unit: object.Object, dropped: List[Bool], owners: List[Int], object_index: Int) -> object.Object {
  var gone: List[Bool] = []
  var sections: List[object.Section] = []
  for index, section in unit.sections {
    let follows = section.kind == abi.SHT_RELA and section.info < dropped.len() and dropped[section.info]
    gone += [dropped[index] or follows or section.kind == abi.SHT_GROUP]
    sections += [if gone[index] { discarded_section(section) } else { section }]
  }
  let symbol_table = unit.symbols
  var edits: List[object.SymbolEdit] = []
  for index in range(unit.first_global, object.symbol_count(symbol_table)) {
    let target = object.symbol_in_section(symbol_table, index)
    if target != null and (target ?? 0) < dropped.len() and dropped[target ?? 0] {
      let owner = if (target ?? 0) < owners.len() and owners[target ?? 0] >= 0 { owners[target ?? 0] } else { object_index }
      let entry = object.symbol_at(symbol_table, index)
      edits += [object.SymbolEdit(index: index, entry: {...entry, bind: abi.STB_GLOBAL, place: object.Undefined, discarded_from: owner})]
    }
  }
  let symbols = object.update_symbols(symbol_table, edits)
  let null_symbol = object.symbol_count(symbol_table) > 0 and object.symbol_undefined(symbol_table, 0)
  let redirect = [match object.symbol_place(symbol_table, index) {
    object.InSection(target) => target < dropped.len() and dropped[target]
    else => false
  } for index in range(unit.first_global)]
  var relocations: List[object.RelocationColumns] = []
  for index, entries in unit.relocations {
    if gone[index] {
      relocations += [object.empty_relocations()]
    } else if null_symbol and tolerant(unit.sections[index]) {
      let entry_symbols = entries.symbols
      var moved_symbols = entry_symbols
      var changed = false
      for entry_index in range(object.relocation_count(entries)) {
        let symbol_index = entry_symbols[entry_index]
        if symbol_index < redirect.len() and redirect[symbol_index] {
          moved_symbols[entry_index] = 0
          changed = true
        }
      }
      relocations += [if changed { {...entries, symbols: moved_symbols} } else { entries }]
    } else {
      relocations += [entries]
    }
  }
  {...unit, sections: sections, symbols: symbols, relocations: relocations}
}

pure ignored_section(section: object.Section) -> Bool {
  section.kind != abi.SHT_NULL and section.kind != abi.SHT_GROUP and section.name in IGNORED_LINKONCE
}

pure without_ignored(unit: object.Object) -> object.Object {
  var gone: List[Bool] = []
  var any = false
  for section in unit.sections {
    let dead = ignored_section(section)
    gone += [dead]
    if dead { any = true }
  }
  if !any { return unit }
  var sections: List[object.Section] = []
  for index, section in unit.sections {
    sections += [if gone[index] { discarded_section(section) } else { section }]
  }
  let symbol_table = unit.symbols
  var edits: List[object.SymbolEdit] = []
  for index in range(unit.first_global, object.symbol_count(symbol_table)) {
    let target = object.symbol_in_section(symbol_table, index)
    if target != null and (target ?? 0) < gone.len() and gone[target ?? 0] {
      edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), place: object.Undefined})]
    }
  }
  let symbols = object.update_symbols(symbol_table, edits)
  var relocations: List[object.RelocationColumns] = []
  for index, entries in unit.relocations {
    if index < gone.len() and gone[index] { relocations += [object.empty_relocations()] } else { relocations += [entries] }
  }
  {...unit, sections: sections, symbols: symbols, relocations: relocations}
}

## Keeps the first COMDAT group of each signature in input order and discards the rest. The members of a discarded group
## are discarded sections, and the global symbols defined in them become undefined, so they resolve to the kept copy.
## Every group section is discarded too, kept groups included: an executable has none.
## The x86 get_pc_thunk and __gxx_personality_v0 linkonce sections are ignored as the donor ignores them.
## A local symbol in a discarded section stays; only relocations in debug sections and .eh_frame are redirected to the
## null symbol, and in a loaded section such a reference fails when the symbol's address is needed.
export pure deduplicate(objects: List[object.Object]) -> List[object.Object] {
  var seen: Map[Int] = {}
  var result: List[object.Object] = []
  for object_index, original in objects {
    let unit = without_ignored(original)
    let found = losers(unit, seen, object_index)
    seen = found.seen
    result += [if unit.groups.is_empty() { unit } else { drop(unit, found.dropped, found.owners, object_index) }]
  }
  result
}
