##! Symbols that mark the edges of output sections, of segments and of the image.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.layout.initfini

const STV_HIDDEN = 2

# The linker-defined names an input may not replace except when no input defines them: end, etext, edata, __dso_handle.
const CONDITIONAL_NAMES = ["end", "etext", "edata", "__dso_handle"]

# Fixed order of the unconditional linker symbols, as the donor adds them.
const ALWAYS_NAMES = [
  "__ehdr_start", "__init_array_start", "__init_array_end", "__fini_array_start", "__fini_array_end",
  "__preinit_array_start", "__preinit_array_end", "__bss_start", "_end", "_etext", "_edata",
  "__executable_start", "__rela_iplt_start", "__rela_iplt_end",
]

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

const STANDARD = [
  "__ehdr_start",
  "__init_array_start",
  "__init_array_end",
  "__fini_array_start",
  "__fini_array_end",
  "__preinit_array_start",
  "__preinit_array_end",
  "__bss_start",
  "_end",
  "_etext",
  "_edata",
  "__executable_start",
  "__rela_iplt_start",
  "__rela_iplt_end",
  "end",
  "etext",
  "edata",
  "__dso_handle",
]
const HIDDEN = 2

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

pure physical_boundary(name: Str, section_names: Map[Bool], physical: Bool) -> object.Place? {
  if !physical { return null }
  for prefix in ["__phys_start_", "__phys_stop_"] {
    if !name.starts_with(prefix) { continue }
    let section = name.byte_slice(prefix.byte_len())
    if !is_identifier(section) or section not in section_names { return null }
    return if prefix == "__phys_start_" { object.PhysChunkStart(section) } else { object.PhysChunkEnd(section) }
  }
  null
}

# Whether a synthetic symbol of this name overrides an input definition, as the donor's internal object takes priority.
pure always_synthetic(name: Str, section_names: Map[Bool], physical: Bool) -> Bool {
  if name in CONDITIONAL_NAMES { return false }
  if name in ALWAYS_NAMES or boundary(name, section_names) != null or physical_boundary(name, section_names, physical) != null { return true }
  for array in [abi.SHT_INIT_ARRAY, abi.SHT_FINI_ARRAY, abi.SHT_PREINIT_ARRAY] {
    let stem = initfini.name_of(array).byte_slice(1)
    if name == f"__{stem}_start" or name == f"__{stem}_end" { return true }
  }
  false
}

pure table(objects: List[object.Object]) -> Map[Bool] {
  var section_names: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      if is_identifier(section.name) { section_names[section.name] = true }
    }
  }
  section_names
}

## Turns input definitions of synthetic symbols that the donor's internal object overrides into references, so the
## linker object's definition wins without a duplicate. end, etext, edata and __dso_handle keep an input definition.
export pure overridden(objects: List[object.Object], physical: Bool = false) -> List[object.Object] {
  let section_names = table(objects)
  var result: List[object.Object] = []
  for unit in objects {
    var symbols = unit.symbols
    var changed = false
    for index in range(unit.first_global, symbols.len()) {
      let symbol = symbols[index]
      if symbol.place is object.Undefined { continue }
      if !always_synthetic(symbol.name, section_names, physical) { continue }
      symbols[index] = {...symbol, value: 0, size: 0, bind: abi.STB_GLOBAL, place: object.Undefined}
      changed = true
    }
    result += [if changed { {...unit, symbols: symbols} } else { unit }]
  }
  result
}

pure synthetic(name: Str, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: place)
}

pure boundaries_in_order(objects: List[object.Object]) -> List[Str] {
  var names: List[Str] = []
  var seen: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 or !is_identifier(section.name) { continue }
      for name in [f"__start_{section.name}", f"__stop_{section.name}"] {
        if name in seen { continue }
        seen[name] = true
        names += [name]
      }
    }
  }
  names
}

pure physical_in_order(objects: List[object.Object]) -> List[Str] {
  var names: List[Str] = []
  var seen: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 or !is_identifier(section.name) { continue }
      for name in [f"__phys_start_{section.name}", f"__phys_stop_{section.name}"] {
        if name in seen { continue }
        seen[name] = true
        names += [name]
      }
    }
  }
  names
}

## Defines each boundary symbol that an input refers to and none defines. With physical, also defines the physical
## start and stop symbols of every allocated section with an identifier name, as --physical-image-base does. With
## complete, also defines every standard synthetic symbol, including unreferenced ones, as the donor emits.
export pure part(objects: List[object.Object], sites: Map[plan.Site], physical: Bool = false, complete: Bool = false) -> linker.Part {
  var section_names: Map[Bool] = {}
  var arrays: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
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
        if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 or !is_identifier(section.name) { continue }
        for name in [f"__phys_start_{section.name}", f"__phys_stop_{section.name}"] {
          if name in seen or name in sites { continue }
          seen[name] = true
          let place = if name.starts_with("__phys_start_") { object.PhysChunkStart(section.name) } else { object.PhysChunkEnd(section.name) }
          symbols += [synthetic(name, place)]
        }
      }
    }
  }
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if symbol.name in seen { continue }
      if symbol.place is object.Undefined {
        if symbol.name in sites { continue }
      } else if !complete or !always_synthetic(symbol.name, section_names, physical) {
        continue
      }
      if symbol.name in sites and !always_synthetic(symbol.name, section_names, physical) { continue }
      seen[symbol.name] = true
      let fixed = standard(symbol.name, arrays)
      let place = if fixed != null { fixed } else { boundary(symbol.name, section_names) }
      if place != null {
        symbols += [synthetic(symbol.name, place)]
      }
    }
  }
  if complete {
    for name in ALWAYS_NAMES + CONDITIONAL_NAMES {
      if name in seen { continue }
      if name in sites and !always_synthetic(name, section_names, physical) { continue }
      let fixed = standard(name, arrays)
      if fixed != null {
        seen[name] = true
        symbols += [synthetic(name, fixed)]
      }
    }
    for name in boundaries_in_order(objects) {
      if name in seen or name in sites { continue }
      let place = boundary(name, section_names)
      if place != null {
        seen[name] = true
        symbols += [synthetic(name, place)]
      }
    }
    if physical {
      for name in physical_in_order(objects) {
        if name in seen or name in sites { continue }
        let place = physical_boundary(name, section_names, true)
        if place != null {
          seen[name] = true
          symbols += [synthetic(name, place)]
        }
      }
    }
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}
