##! Symbols that mark the edges of output sections, of segments and of the image.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.elf.names
use src.layout.initfini

const STV_HIDDEN = 2
const MERGED_NAMES = [".text", ".rodata", ".data", ".bss", ".tdata", ".tbss"]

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

## Defines each boundary symbol, for every section that has a C identifier name or, with --start-stop, a sanitized
## one; protected makes them exported with default visibility instead of hidden. Standard names are defined only when
## an input refers to them and none defines.
export pure part(objects: List[object.Object], sites: Map[plan.Site], start_stop: Bool = false, protected: Bool = false) -> linker.Part {
  var section_names: Map[Bool] = {}
  var arrays: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      section_names[merged_name(section.name)] = true
      let array = initfini.output_name(section.name, section.kind)
      if array != null { arrays[array] = true }
    }
  }
  let visibility = if protected { 0 } else { STV_HIDDEN }
  var symbols: List[object.Symbol] = []
  var seen: Map[Bool] = {}
  for {key: name} in section_names {
    let suffix = start_stop_suffix(name, start_stop)
    if suffix == null { continue }
    for prefix in ["__start_", "__stop_"] {
      let symbol_name = prefix + (suffix ?? "")
      if symbol_name in seen { continue }
      seen[symbol_name] = true
      let place = if prefix == "__start_" { object.ChunkStart(name) } else { object.ChunkEnd(name) }
      symbols += [object.Symbol(name: symbol_name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: visibility, place: place)]
    }
  }
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if !(symbol.place is object.Undefined) or symbol.name in sites or symbol.name in seen { continue }
      seen[symbol.name] = true
      let fixed = standard(symbol.name, arrays)
      let place = if fixed != null { fixed } else { boundary(symbol.name, section_names) }
      if place != null {
        symbols += [object.Symbol(name: symbol.name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: visibility, place: place)]
      }
    }
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}
