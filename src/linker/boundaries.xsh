##! Symbols that mark the edges of output sections.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan

pure is_identifier(name: Str) -> Bool {
  rx"^[A-Za-z_][A-Za-z0-9_]*$".matches(name)
}

pure boundary(name: Str, section_names: Map[Bool]) -> object.Place? {
  for prefix in ["__start_", "__stop_"] {
    if !name.starts_with(prefix) { continue }
    let section = name.byte_slice(prefix.byte_len())
    if !is_identifier(section) or section not in section_names { return null }
    return if prefix == "__start_" { object.ChunkStart(section) } else { object.ChunkEnd(section) }
  }
  null
}

## Defines each boundary symbol that an input refers to and none defines.
export pure part(objects: List[object.Object], sites: Map[plan.Site]) -> linker.Part {
  var section_names: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.flags.word_and(abi.SHF_ALLOC) != 0 { section_names[section.name] = true }
    }
  }
  var symbols: List[object.Symbol] = []
  var seen: Map[Bool] = {}
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if !(symbol.place is object.Undefined) or symbol.name in sites or symbol.name in seen { continue }
      seen[symbol.name] = true
      let place = boundary(symbol.name, section_names)
      if place != null {
        symbols += [object.Symbol(name: symbol.name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)]
      }
    }
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}
