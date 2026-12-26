##! Constructor, destructor and pre-constructor arrays: their output names and the order of their members.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan

# Members without a numeric suffix come after every numbered one.
const UNNUMBERED = 65536

pure array_of(name: Str, kind: Int) -> Int {
  if kind == abi.SHT_INIT_ARRAY or name == ".init_array" or name.starts_with(".init_array.") { return abi.SHT_INIT_ARRAY }
  if kind == abi.SHT_FINI_ARRAY or name == ".fini_array" or name.starts_with(".fini_array.") { return abi.SHT_FINI_ARRAY }
  if kind == abi.SHT_PREINIT_ARRAY or name == ".preinit_array" or name.starts_with(".preinit_array.") { return abi.SHT_PREINIT_ARRAY }
  0
}

## The output section name of an array's type.
export pure name_of(array: Int) -> Str {
  if array == abi.SHT_INIT_ARRAY { return ".init_array" }
  if array == abi.SHT_FINI_ARRAY { return ".fini_array" }
  ".preinit_array"
}

## The output section an input section joins when it is an array, else null. A section of an array type always is one.
export pure output_name(name: Str, kind: Int) -> Str? {
  let array = array_of(name, kind)
  if array == 0 { null } else { name_of(array) }
}

## The type an output section of this name has, or 0.
export pure kind_of(name: Str) -> Int {
  array_of(name, 0)
}

# The number after the last dot of a section name.
pure numeric_suffix(name: Str) -> Int? {
  let parts = name.split(".")
  if parts.len() < 2 { return null }
  let digits = parts[parts.len() - 1]
  if !rx"^-?[0-9]+$".matches(digits) { return null }
  match digits.parse_int() {
    Ok(value) => value
    Err(_) => null
  }
}

pure priority(name: Str) -> Int {
  numeric_suffix(name) ?? UNNUMBERED
}

pure legacy_name(name: Str) -> Bool {
  name == ".ctors" or name.starts_with(".ctors.") or name == ".dtors" or name.starts_with(".dtors.")
}

pure legacy_priority(unit_name: Str, name: Str) -> Int {
  if unit_name.find("crtbegin") != null { return -2 }
  if unit_name.find("crtend") != null { return 65536 }
  numeric_suffix(name) ?? -1
}

pure legacy_key(unit_name: Str, name: Str) -> Int {
  65535 - legacy_priority(unit_name, name)
}

pure legacy_output(unit_name: Str, name: Str) -> Str {
  let target = if name == ".dtors" or name.starts_with(".dtors.") { ".fini_array" } else { ".init_array" }
  let key = legacy_key(unit_name, name)
  if key == UNNUMBERED { target } else { f"{target}.{key}" }
}

pure reversed_words(data: Bytes, word: Int) -> Bytes {
  var parts: List[Bytes] = []
  let count = data.len() / word
  for index in range(count) {
    parts += [data.slice((count - 1 - index) * word, length: word)]
  }
  bytes.concat(parts)
}

## Merges .ctors/.dtors sections that carry relocations into .init_array/.fini_array, reversing their words and
## relocation offsets, when the inputs also have an array section of the standard kind, as the donor does.
export pure convert_legacy(objects: List[object.Object]) -> Result[List[object.Object], failure.LinkError] {
  var has_legacy = false
  var has_arrays = false
  for unit in objects {
    for section in unit.sections {
      if legacy_name(section.name) { has_legacy = true }
      if section.kind == abi.SHT_INIT_ARRAY or section.kind == abi.SHT_FINI_ARRAY or section.kind == abi.SHT_PREINIT_ARRAY { has_arrays = true }
    }
  }
  if !has_legacy or !has_arrays { return Ok(objects) }
  var result: List[object.Object] = []
  for unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    var changed = false
    for index, section in unit.sections {
      if !legacy_name(section.name) { continue }
      let entries = relocations[index]
      let entry_count = object.relocation_count(entries)
      if entry_count == 0 { continue }
      if section.size % 8 != 0 or section.data.len() != section.size { return Err(failure.malformed(unit.name, "section corrupted")) }
      let entry_offsets = entries.offsets
      let entry_kinds = entries.kinds
      let entry_symbols = entries.symbols
      let entry_addends = entries.addends
      for entry_index in range(entry_count) {
        if entry_offsets[entry_index] < 0 or entry_offsets[entry_index] + 8 > section.size { return Err(failure.malformed(unit.name, "section corrupted")) }
      }
      let order = [entry_index for entry_index in range(entry_count)] |> sort-by { |entry_index| section.size - entry_offsets[entry_index] - 8 }
      var moved_offsets: List[Int] = []
      var moved_kinds: List[Int] = []
      var moved_symbols: List[Int] = []
      var moved_addends: List[Int] = []
      for entry_index in order {
        moved_offsets += [section.size - entry_offsets[entry_index] - 8]
        moved_kinds += [entry_kinds[entry_index]]
        moved_symbols += [entry_symbols[entry_index]]
        moved_addends += [entry_addends[entry_index]]
      }
      let kind = if section.name == ".dtors" or section.name.starts_with(".dtors.") { abi.SHT_FINI_ARRAY } else { abi.SHT_INIT_ARRAY }
      sections[index] = {...section, name: legacy_output(unit.name, section.name), kind: kind, data: reversed_words(section.data, 8)}
      relocations[index] = object.RelocationColumns(offsets: moved_offsets, kinds: moved_kinds, symbols: moved_symbols, addends: moved_addends)
      changed = true
    }
    result += [if changed { {...unit, sections: sections, relocations: relocations} } else { unit }]
  }
  Ok(result)
}

## Orders the members of an array section by priority, equal ones in input order, and lays them out again.
export pure ordered(chunk: plan.Chunk, objects: List[object.Object]) -> plan.Chunk {
  let array = kind_of(chunk.name)
  if array == 0 { return chunk }
  let members = chunk.pieces |> sort-by { |piece| priority(objects[piece.object].sections[piece.section].name) }
  var pieces: List[plan.Piece] = []
  var size = 0
  for piece in members {
    let section = objects[piece.object].sections[piece.section]
    let offset = (size + section.align - 1) / section.align * section.align
    pieces += [plan.Piece(object: piece.object, section: piece.section, offset: offset)]
    size = offset + section.size
  }
  {...chunk, kind: array, size: size, pieces: pieces}
}
