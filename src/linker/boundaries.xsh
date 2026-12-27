##! Symbols that mark the edges of output sections, of segments and of the image.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.elf.names
use src.layout.initfini

const STV_HIDDEN = 2
const MERGED_NAMES = [".text", ".rodata", ".data", ".bss", ".tdata", ".tbss"]

# The linker-defined names an input may not replace except when no input defines them: end, etext, edata, __dso_handle.
const CONDITIONAL_NAMES = ["end", "etext", "edata", "__dso_handle"]

# Fixed order of the unconditional linker symbols, as the donor adds them.
const ALWAYS_NAMES = [
  "__ehdr_start", "__init_array_start", "__init_array_end", "__fini_array_start", "__fini_array_end",
  "__preinit_array_start", "__preinit_array_end", "__bss_start", "_end", "_etext", "_edata",
  "__executable_start", "__rela_iplt_start", "__rela_iplt_end",
]
const ARRAY_BOUNDARIES = [
  "__init_array_start", "__init_array_end", "__fini_array_start", "__fini_array_end",
  "__preinit_array_start", "__preinit_array_end",
]

## Whether a section name is a C identifier, so that `__start_NAME` and `__stop_NAME` can bound it.
export pure is_identifier(name: Str) -> Bool {
  rx"^[A-Za-z_][A-Za-z0-9_]*$".matches(name)
}

pure merged_name(name: Str) -> Str {
  if name == ".data.rel.ro" or name.starts_with(".data.rel.ro.") { return ".data.rel.ro" }
  for base in MERGED_NAMES {
    if name == base or name.starts_with(base + ".") { return base }
  }
  name
}

# The suffix of __start_NAME and __stop_NAME for an output section, or null when it gets none. A C identifier is used
# as is; with --start-stop a section name loses its leading dot and each byte that is not a letter or digit becomes _.
pure start_stop_suffix(name: Str, start_stop: Bool) -> Str? {
  if is_identifier(name) { return name }
  if !start_stop { return null }
  let bare = names.encode(name)
  var start = 0
  if bare.len() > 0 and (bare.byte_at(0) ?? 0) == 46 { start = 1 }
  var out: List[Int] = []
  for index in range(start, bare.len()) {
    let byte = bare.byte_at(index) ?? 0
    if (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) {
      out += [byte]
    } else {
      out += [95]
    }
  }
  match bytes.from_ints(out) {
    Ok(data) => match data.utf8() {
      Ok(text) => text
      Err(_) => ""
    }
    Err(_) => ""
  }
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
    "_TLS_MODULE_BASE_" => object.TlsBlockStart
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
pure always_synthetic(name: Str, section_names: Map[Bool], physical: Bool, start_stop: Bool = false) -> Bool {
  if !name.starts_with("_") { return false }
  if name in CONDITIONAL_NAMES { return false }
  if name == "_TLS_MODULE_BASE_" { return true }
  if name in ALWAYS_NAMES or name in ARRAY_BOUNDARIES { return true }
  let named_boundary = boundary(name, section_names)
  if named_boundary != null { return true }
  let named_physical = physical_boundary(name, section_names, physical)
  if named_physical != null { return true }
  if start_stop {
    for prefix in ["__start_", "__stop_"] {
      if !name.starts_with(prefix) { continue }
      let suffix = name.byte_slice(prefix.byte_len())
      for {key: section} in section_names {
        let candidate = start_stop_suffix(section, start_stop)
        if candidate == suffix { return true }
      }
    }
  }
  false
}

pure table(objects: List[object.Object]) -> Map[Bool] {
  var section_names: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      if is_identifier(section.name) { section_names[merged_name(section.name)] = true }
    }
  }
  section_names
}

## Turns input definitions of synthetic symbols that the donor's internal object overrides into references, so the
## linker object's definition wins without a duplicate. end, etext, edata and __dso_handle keep an input definition.
export pure overridden(objects: List[object.Object], physical: Bool = false, start_stop: Bool = false) -> List[object.Object] {
  let section_names = table(objects)
  var result: List[object.Object] = []
  for unit in objects {
    let table = unit.symbols
    var edits: List[object.SymbolEdit] = []
    for index in range(unit.first_global, object.symbol_count(table)) {
      let name = table.names[index]
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED { continue }
      let synthetic = always_synthetic(name, section_names, physical, start_stop)
      if !synthetic { continue }
      edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(table, index), value: 0, size: 0, bind: abi.STB_GLOBAL, place: object.Undefined})]
    }
    result += [if edits.is_empty() { unit } else { {...unit, symbols: object.update_symbols(table, edits)} }]
  }
  result
}

pure synthetic(name: Str, place: object.Place, visibility: Int = STV_HIDDEN) -> object.Symbol {
  let kind = if name == "_TLS_MODULE_BASE_" { abi.STT_TLS } else { 0 }
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: kind, visibility: visibility, place: place)
}

pure section_names_in_order(objects: List[object.Object]) -> List[Str] {
  var names: List[Str] = []
  var seen: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let name = merged_name(section.name)
      if name in seen { continue }
      seen[name] = true
      names += [name]
    }
  }
  names
}

pure boundaries_in_order(objects: List[object.Object]) -> List[Str] {
  var names: List[Str] = []
  var seen: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL { continue }
      if section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let identifier = is_identifier(section.name)
      if !identifier { continue }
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
      if section.kind == abi.SHT_NULL { continue }
      if section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let identifier = is_identifier(section.name)
      if !identifier { continue }
      for name in [f"__phys_start_{section.name}", f"__phys_stop_{section.name}"] {
        if name in seen { continue }
        seen[name] = true
        names += [name]
      }
    }
  }
  names
}

## Defines each boundary symbol, for every section that has a C identifier name or, with --start-stop, a sanitized
## one; protected makes the boundary symbols exported with default visibility instead of hidden. With physical, also
## defines the physical start and stop symbols of every allocated section with an identifier name, as
## --physical-image-base does. With complete, also defines every standard synthetic symbol, including unreferenced
## ones, as the donor emits.
export pure part(objects: List[object.Object], sites: Map[plan.Site], physical: Bool = false, complete: Bool = false, start_stop: Bool = false, protected: Bool = false) -> linker.Part {
  var section_names: Map[Bool] = {}
  var arrays: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      section_names[merged_name(section.name)] = true
      let array = initfini.output_name(section.name, section.kind)
      if array != null { arrays[array] = true }
    }
  }
  let boundary_visibility = if protected { 0 } else { STV_HIDDEN }
  var symbols: List[object.Symbol] = []
  var seen: Map[Bool] = {}
  if physical {
    for unit in objects {
      for section in unit.sections {
        if section.kind == abi.SHT_NULL { continue }
        if section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
        let identifier = is_identifier(section.name)
        if !identifier { continue }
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let name = table.names[index]
      if name in seen { continue }
      let tag = object.symbol_place_tag(table, index)
      let undefined = tag == object.PLACE_UNDEFINED
      if undefined {
        if name in sites { continue }
      } else {
        if !complete { continue }
        let synthetic_name = always_synthetic(name, section_names, physical, start_stop)
        if !synthetic_name { continue }
      }
      if name in sites {
        let synthetic_name = always_synthetic(name, section_names, physical, start_stop)
        if !synthetic_name { continue }
      }
      let fixed = standard(name, arrays)
      var place = fixed
      if fixed == null {
        place = boundary(name, section_names)
      }
      if place != null {
        seen[name] = true
        symbols += [synthetic(name, place, if fixed == null { boundary_visibility } else { STV_HIDDEN })]
      }
    }
  }
  if complete {
    for name in ALWAYS_NAMES + CONDITIONAL_NAMES {
      if name in seen { continue }
      if name in sites {
        let synthetic_name = always_synthetic(name, section_names, physical, start_stop)
        if !synthetic_name { continue }
      }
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
        symbols += [synthetic(name, place, boundary_visibility)]
      }
    }
    if start_stop {
      for name in section_names_in_order(objects) {
        let suffix = start_stop_suffix(name, start_stop)
        if suffix == null { continue }
        for prefix in ["__start_", "__stop_"] {
          let symbol_name = prefix + (suffix ?? "")
          if symbol_name in seen or symbol_name in sites { continue }
          seen[symbol_name] = true
          let place = if prefix == "__start_" { object.ChunkStart(name) } else { object.ChunkEnd(name) }
          symbols += [synthetic(symbol_name, place, boundary_visibility)]
        }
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
