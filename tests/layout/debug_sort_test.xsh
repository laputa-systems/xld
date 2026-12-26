use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.debug_sort
use src.layout.merge

const MERGE_STRINGS = 48
const BYTE = 1

pure section(name: Str, flags: Int, entry_size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: flags, align: 1, entry_size: entry_size, size: data.len(), link: 0, info: 0, data: data)
}

pure unit(name: Str, info: Bytes, strings: Bytes) -> object.Object {
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      section(".debug_str", MERGE_STRINGS, BYTE, strings),
      section(".debug_info", 0, 0, info),
    ], 
    symbols: object.columns_of_symbols([]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
}

# A 12-byte compilation unit whose leading word is size: 0xffffffff marks a 64-bit unit and the next 8 bytes its size.
pure dwarf32_unit() -> Bytes {
  b"\x04\0\0\0\x05\0\x01\0\0\0\0\0"
}

pure dwarf64_unit() -> Bytes {
  b"\xff\xff\xff\xff\0\0\0\0\0\0\0\0"
}

test a_leading_32_bit_unit_is_dwarf32 {
  assert debug_sort.is_dwarf32(unit("a.o", dwarf32_unit(), b""))
}

test a_64_bit_unit_is_not_dwarf32 {
  assert !debug_sort.is_dwarf32(unit("a.o", dwarf64_unit(), b""))
}

test a_later_32_bit_unit_makes_a_combined_section_dwarf32 {
  let combined = bytes.concat([dwarf64_unit(), dwarf32_unit()])
  assert debug_sort.is_dwarf32(unit("c.o", combined, b""))
}

pure no_info(name: Str) -> object.Object {
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      section(".debug_str", MERGE_STRINGS, BYTE, b"x\0"),
    ], 
    symbols: object.columns_of_symbols([]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
}

test an_object_without_debug_info_is_not_dwarf32_and_not_mixed {
  assert !debug_sort.is_dwarf32(no_info("a.o"))
  assert !debug_sort.mixed([unit("a.o", dwarf32_unit(), b""), no_info("b.o")])
}

test sorting_moves_dwarf32_chunks_first {
  let objects = [unit("a.o", dwarf64_unit(), b""), unit("b.o", dwarf32_unit(), b"")]
  let chunk = plan.Chunk(
    name: ".debug_info", kind: abi.SHT_PROGBITS, flags: 0, align: 1, address: 0, offset: 0, size: 24,
    pieces: [plan.Piece(object: 0, section: 2, offset: 0), plan.Piece(object: 1, section: 2, offset: 12)],
  )
  let sorted = debug_sort.sort_chunks([chunk], objects, true)
  assert sorted[0].pieces[0].object == 1
  assert sorted[0].pieces[0].offset == 0
  assert sorted[0].pieces[1].object == 0
  assert sorted[0].pieces[1].offset == 12
}

test sorting_leaves_the_order_alone_without_force_under_the_threshold {
  let objects = [unit("a.o", dwarf64_unit(), b""), unit("b.o", dwarf32_unit(), b"")]
  let chunk = plan.Chunk(
    name: ".debug_info", kind: abi.SHT_PROGBITS, flags: 0, align: 1, address: 0, offset: 0, size: 24,
    pieces: [plan.Piece(object: 0, section: 2, offset: 0), plan.Piece(object: 1, section: 2, offset: 12)],
  )
  let kept = debug_sort.sort_chunks([chunk], objects, false)
  assert kept[0].pieces[0].object == 0
}

test merged_debug_strings_put_dwarf32_entries_first {
  let objects = [unit("a.o", dwarf64_unit(), b"z\0"), unit("b.o", dwarf32_unit(), b"a\0")]
  let plain = merge.merge(objects)?
  assert plain.part.sections[0].data == b"z\0a\0"
  let sorted = merge.merge(objects, null, true)?
  assert sorted.part.sections[0].data == b"a\0z\0"
}

test a_huge_64_bit_size_is_not_a_crash {
  let huge = b"\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x7f"
  assert !debug_sort.is_dwarf32(unit("a.o", huge, b""))
}
