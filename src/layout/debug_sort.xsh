##! Orders DWARF32 debug contributions before DWARF64 ones, so 32-bit debug relocations overflow later.
##! Donor: mold elf/passes.rs sort_debug_info_sections and elf/input_files.rs is_dwarf32.

use src.contracts.abi
use src.contracts.object
use src.contracts.plan

# The donor sorts once a debug section reaches the size a 32-bit relocation cannot reach, and tests force it
# for small sections by setting MOLD_DEBUG in the environment.
const SORT_THRESHOLD = 4294967295

pure u32_at(data: Bytes, at: Int) -> Int {
  let b0 = (data.byte_at(at) ?? 0).word_and(255)
  let b1 = (data.byte_at(at + 1) ?? 0).word_and(255).word_shl(8)
  let b2 = (data.byte_at(at + 2) ?? 0).word_and(255).word_shl(16)
  let b3 = (data.byte_at(at + 3) ?? 0).word_and(255).word_shl(24)
  b0.word_or(b1).word_or(b2).word_or(b3)
}

pure u64_at(data: Bytes, at: Int) -> Int {
  u32_at(data, at).word_or(u32_at(data, at + 4).word_shl(32))
}

# The donor's twelve-byte probe: a compilation unit whose leading size word is not -1 is DWARF32. A section from
# `-r` may hold several units; scan past each 64-bit unit to find a 32-bit one.
pure section_dwarf32(section: object.Section) -> Bool {
  if section.size < 12 or section.data.len() < 12 { return true }
  let data = section.data
  if u32_at(data, 0) != 4294967295 { return true }
  let first = u64_at(data, 4)
  if first < 0 or first > 9223372036854775807 - 12 { return false }
  let total = first + 12
  if total == section.size { return false }
  if total <= 0 or total > data.len() { return false }
  var at = total
  while at + 12 <= data.len() {
    if u32_at(data, at) != 4294967295 { return true }
    let size = u64_at(data, at + 4)
    if size < 0 or size > 9223372036854775807 - 12 { return false }
    let step = size + 12
    if step <= 0 or step > data.len() - at { return false }
    at += step
  }
  false
}

## Whether the object carries any unloaded `.debug_info` section.
export pure has_debug_info(unit: object.Object) -> Bool {
  for section in unit.sections {
    if section.name == ".debug_info" and section.kind != abi.SHT_NULL and section.flags.word_and(abi.SHF_ALLOC) == 0 { return true }
  }
  false
}

## Whether any of the object's `.debug_info` sections holds a DWARF32 compilation unit.
export pure is_dwarf32(unit: object.Object) -> Bool {
  for section in unit.sections {
    if section.name != ".debug_info" or section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) != 0 { continue }
    if section_dwarf32(section) { return true }
  }
  false
}

## The objects' DWARF32 class: true for an object whose `.debug_info` holds a DWARF32 unit.
export pure classes(objects: List[object.Object]) -> List[Bool] {
  [has_debug_info(unit) and is_dwarf32(unit) for unit in objects]
}

## Whether some object has DWARF32 debug info and another has DWARF64 debug info. Without both, sorting changes nothing.
export pure mixed(objects: List[object.Object]) -> Bool {
  var has32 = false
  var has64 = false
  for unit in objects {
    if !has_debug_info(unit) { continue }
    if is_dwarf32(unit) { has32 = true } else { has64 = true }
  }
  has32 and has64
}

pure relaid(chunk: plan.Chunk, objects: List[object.Object], pieces: List[plan.Piece]) -> plan.Chunk {
  var cursor = 0
  var out: List[plan.Piece] = []
  for piece in pieces {
    let section = objects[piece.object].sections[piece.section]
    let align = if section.align < 1 { 1 } else { section.align }
    let at = if align <= 1 { cursor } else { (cursor + align - 1) / align * align }
    out += [{...piece, offset: at}]
    cursor = at + section.size
  }
  {...chunk, pieces: out, size: cursor}
}

## Reorders the members of every unloaded, unmerged `.debug_*` output section so DWARF32 members precede the rest.
export pure sort_chunks(chunks: List[plan.Chunk], objects: List[object.Object], force: Bool) -> List[plan.Chunk] {
  if !mixed(objects) { return chunks }
  let near = classes(objects)
  var result: List[plan.Chunk] = []
  for chunk in chunks {
    let eligible = chunk.name.starts_with(".debug_") and chunk.flags.word_and(abi.SHF_ALLOC) == 0 and chunk.flags.word_and(abi.SHF_MERGE) == 0 and (force or chunk.size >= SORT_THRESHOLD)
    if !eligible or chunk.pieces.len() < 2 {
      result += [chunk]
      continue
    }
    var first: List[plan.Piece] = []
    var second: List[plan.Piece] = []
    for piece in chunk.pieces {
      if near[piece.object] { first += [piece] } else { second += [piece] }
    }
    result += [relaid(chunk, objects, first + second)]
  }
  result
}

## Whether a merged output section is sorted under the same rule.
export pure merged_eligible(name: Str, flags: Int, force: Bool, size: Int) -> Bool {
  name.starts_with(".debug_") and flags.word_and(abi.SHF_ALLOC) == 0 and (force or size >= SORT_THRESHOLD)
}
