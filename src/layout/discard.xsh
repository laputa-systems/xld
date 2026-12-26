##! The pass that drops debug information when the request asks for it.

use src.contracts.abi
use src.contracts.object

## True for a section of debug information: not loaded and named .debug_*.
export pure is_debug(section: object.Section) -> Bool {
  section.flags.word_and(abi.SHF_ALLOC) == 0 and section.name.starts_with(".debug_")
}

pure strip_one(unit: object.Object) -> object.Object {
  var sections = unit.sections
  var relocations = unit.relocations
  for index, section in unit.sections {
    if !is_debug(section) { continue }
    sections[index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
    relocations[index] = object.empty_relocations()
  }
  {...unit, sections: sections, relocations: relocations}
}

## Discards every debug section of every object, as --strip-debug asks. Symbols keep their indices.
export pure strip_debug(objects: List[object.Object]) -> List[object.Object] {
  [strip_one(unit) for unit in objects]
}

pure all_zero(data: Bytes) -> Bool {
  if data.len() == 0 { return false }
  for byte in data {
    if byte != 0 { return false }
  }
  true
}

## Converts each allocated, writable, non-executable PROGBITS section with no relocations and non-empty all-zero
## contents to SHT_NOBITS, as --zero-to-bss asks. Symbols keep their places and offsets.
export pure zero_to_bss(objects: List[object.Object]) -> List[object.Object] {
  var result: List[object.Object] = []
  for unit in objects {
    var sections = unit.sections
    var changed = false
    for index, section in unit.sections {
      if section.kind != abi.SHT_PROGBITS { continue }
      let flags = section.flags
      if flags.word_and(abi.SHF_ALLOC) == 0 or flags.word_and(abi.SHF_WRITE) == 0 or flags.word_and(abi.SHF_EXECINSTR) != 0 { continue }
      if object.relocation_count(unit.relocations[index]) != 0 { continue }
      if !all_zero(section.data) { continue }
      sections[index] = {...section, kind: abi.SHT_NOBITS, data: b""}
      changed = true
    }
    result += [if changed { {...unit, sections: sections} } else { unit }]
  }
  result
}
