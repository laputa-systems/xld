##! Constructor, destructor and pre-constructor arrays: their output names and the order of their members.

use src.contracts.abi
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
pure priority(name: Str) -> Int {
  let parts = name.split(".")
  let digits = parts[parts.len() - 1]
  if parts.len() < 2 or !rx"^[0-9]+$".matches(digits) { return UNNUMBERED }
  digits.parse_int() ?? UNNUMBERED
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
