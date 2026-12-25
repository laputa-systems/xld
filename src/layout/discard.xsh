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
    relocations[index] = []
  }
  {...unit, sections: sections, relocations: relocations}
}

## Discards every debug section of every object, as --strip-debug asks. Symbols keep their indices.
export pure strip_debug(objects: List[object.Object]) -> List[object.Object] {
  [strip_one(unit) for unit in objects]
}
