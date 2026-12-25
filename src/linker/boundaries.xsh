##! Symbols that mark the edges of output sections, of segments and of the image.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.layout.initfini

## Whether a section name is a C identifier, so that `__start_NAME` and `__stop_NAME` can bound it.
export pure is_identifier(name: Str) -> Bool {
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

# An array's edge: the output section's, or address 0 for both edges when no input has one, so start equals end.
pure array_edge(output: Str, end: Bool, arrays: Map[Bool]) -> object.Place {
  if output not in arrays { return object.Absolute }
  if end { object.ChunkEnd(output) } else { object.ChunkStart(output) }
}

# The linker-defined names that do not depend on a section's name.
pure standard(name: Str, arrays: Map[Bool]) -> object.Place? {
  match name {
    "__ehdr_start" => object.ImageStart
    "__executable_start" => object.ImageStart
    "__dso_handle" => object.ImageStart
    "__bss_start" => object.BssStart
    "_end" => object.ImageEnd
    "end" => object.ImageEnd
    "_etext" => object.TextEnd
    "etext" => object.TextEnd
    "_edata" => object.DataEnd
    "edata" => object.DataEnd
    "__init_array_start" => array_edge(initfini.name_of(abi.SHT_INIT_ARRAY), false, arrays)
    "__init_array_end" => array_edge(initfini.name_of(abi.SHT_INIT_ARRAY), true, arrays)
    "__fini_array_start" => array_edge(initfini.name_of(abi.SHT_FINI_ARRAY), false, arrays)
    "__fini_array_end" => array_edge(initfini.name_of(abi.SHT_FINI_ARRAY), true, arrays)
    "__preinit_array_start" => array_edge(initfini.name_of(abi.SHT_PREINIT_ARRAY), false, arrays)
    "__preinit_array_end" => array_edge(initfini.name_of(abi.SHT_PREINIT_ARRAY), true, arrays)
    # No input yet makes indirect-function relocations, so the range is empty.
    "__rela_iplt_start" => object.Absolute
    "__rela_iplt_end" => object.Absolute
    else => null
  }
}

## Defines each boundary symbol that an input refers to and none defines. With physical, also defines the physical
## start and stop symbols of every allocated section with an identifier name, as --physical-image-base does.
export pure part(objects: List[object.Object], sites: Map[plan.Site], physical: Bool = false) -> linker.Part {
  var section_names: Map[Bool] = {}
  var arrays: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      section_names[section.name] = true
      let array = initfini.output_name(section.name, section.kind)
      if array != null { arrays[array] = true }
    }
  }
  var symbols: List[object.Symbol] = []
  var seen: Map[Bool] = {}
  if physical {
    for unit in objects {
      for section in unit.sections {
        if section.flags.word_and(abi.SHF_ALLOC) == 0 or !is_identifier(section.name) { continue }
        for name in [f"__phys_start_{section.name}", f"__phys_stop_{section.name}"] {
          if name in seen or name in sites { continue }
          seen[name] = true
          let place = if name.starts_with("__phys_start_") { object.PhysChunkStart(section.name) } else { object.PhysChunkEnd(section.name) }
          symbols += [object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)]
        }
      }
    }
  }
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if !(symbol.place is object.Undefined) or symbol.name in sites or symbol.name in seen { continue }
      seen[symbol.name] = true
      let fixed = standard(symbol.name, arrays)
      let place = if fixed != null { fixed } else { boundary(symbol.name, section_names) }
      if place != null {
        symbols += [object.Symbol(name: symbol.name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)]
      }
    }
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}
