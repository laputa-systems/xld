use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.layout.merge

const STRINGS = 50
const MERGE_ONLY = 18
const ALLOC_DATA = 3
const R_64 = 1
const R_PC32 = 2

pure section(name: Str, flags: Int, align: Int, entry_size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: flags, align: align, entry_size: entry_size, size: data.len(), link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure local(name: Str, kind: Int, value: Int, index: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: abi.STB_LOCAL, kind: kind, visibility: 0, place: object.InSection(index))
}

pure global(name: Str, value: Int, index: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.InSection(index))
}

pure nothing() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

# Section 1 is the mergeable one, section 2 is .data with the given relocations.
pure unit(name: Str, strings: object.Section, extra: List[object.Symbol], relocations: List[object.Relocation]) -> object.Object {
  let section_symbol = local("", abi.STT_SECTION, 0, 1)
  let data = section(".data", ALLOC_DATA, 8, 0, bytes.zero(16)?)
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [null_section(), strings, data], 
    symbols: object.columns_of_symbols([nothing(), section_symbol] + extra), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [], relocations]), 
  )
}

# Section 1 is the mergeable one, section 2 is .text with the given relocations.
pure instruction_unit(name: Str, strings: object.Section, extra: List[object.Symbol], relocations: List[object.Relocation]) -> object.Object {
  let section_symbol = local("", abi.STT_SECTION, 0, 1)
  let code = section(".text", abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 0, bytes.zero(16)?)
  object.Object(
    name: name,
    machine: request.Amd64,
    sections: [null_section(), strings, code],
    symbols: object.columns_of_symbols([nothing(), section_symbol] + extra),
    first_global: 2,
    relocations: object.columns_of_relocation_sections([[], [], relocations]),
  )
}

pure plain(name: Str, text: Bytes) -> object.Object {
  unit(name, section(".rodata.str1.1", STRINGS, 1, 1, text), [], [])
}

pure reloc(offset: Int, kind: Int, symbol: Int, addend: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: addend)
}

pure merged_data(result: merge.Merged, index: Int) -> Bytes {
  result.part.sections[index].data
}

pure is_malformed(result: Result[merge.Merged, failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

test equal_strings_become_one_in_shard_order {
  let result = merge.merge([plain("a.o", b"a\0b\0"), plain("b.o", b"b\0c\0")])?
  assert result.part.sections.len() == 1
  assert result.part.sections[0].name == ".rodata.str1.1"
  assert result.part.sections[0].flags == STRINGS
  assert merged_data(result, 0) == b"c\0b\0a\0"
  for unit in result.objects {
    assert unit.sections[1].kind == abi.SHT_NULL
    assert unit.sections[1].size == 0
    assert unit.sections[1].data == b""
  }
}

test empty_strings_are_entries_too {
  let result = merge.merge([plain("a.o", b"\0x\0\0"), plain("b.o", b"\0y\0")])?
  assert merged_data(result, 0) == b"y\0\0x\0"
}

test wide_strings_end_at_a_wide_terminator {
  let wide = section(".rodata.str4.4", STRINGS, 4, 4, b"a\0\0\0\0\0\0\0b\0\0\0\0\0\0\0")
  let again = section(".rodata.str4.4", STRINGS, 4, 4, b"b\0\0\0\0\0\0\0c\0\0\0\0\0\0\0")
  let result = merge.merge([unit("a.o", wide, [], []), unit("b.o", again, [], [])])?
  assert merged_data(result, 0) == b"a\0\0\0\0\0\0\0b\0\0\0\0\0\0\0c\0\0\0\0\0\0\0"
  assert result.part.sections[0].entry_size == 4
  assert result.part.sections[0].align == 4
}

test a_wide_string_may_hold_a_zero_byte {
  let wide = section(".rodata.str2.2", STRINGS, 2, 2, b"a\0\0a\0\0")
  let result = merge.merge([unit("a.o", wide, [], [])])?
  assert merged_data(result, 0) == b"a\0\0a\0\0"
}

test fixed_size_entries_merge_without_strings_flag {
  let first = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x01\0\0\0\x02\0\0\0\x01\0\0\0")
  let second = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x02\0\0\0\x03\0\0\0")
  let result = merge.merge([unit("a.o", first, [], []), unit("b.o", second, [], [])])?
  assert merged_data(result, 0) == b"\x02\0\0\0\x01\0\0\0\x03\0\0\0"
}

test entries_keep_the_alignment_of_their_section {
  let loose = section(".rodata.str1.1", STRINGS, 1, 1, b"a\0")
  let wide = section(".rodata.str1.8", STRINGS, 8, 1, b"a\0b\0")
  let result = merge.merge([unit("a.o", loose, [], []), unit("b.o", wide, [], [])])?
  assert result.part.sections.len() == 2
  assert merged_data(result, 0) == b"a\0"
  assert merged_data(result, 1) == b"b\0\0\0\0\0\0\0a\0\0\0\0\0\0\0"
  assert result.part.sections[1].align == 8
}

test an_entry_takes_the_largest_alignment_of_its_sections {
  let loose = section(".mine", STRINGS, 1, 1, b"a\0")
  let wide = section(".mine", STRINGS, 8, 1, b"b\0a\0")
  let result = merge.merge([unit("a.o", loose, [], []), unit("b.o", wide, [], [])])?
  assert merged_data(result, 0) == b"b\0\0\0\0\0\0\0a\0\0\0\0\0\0\0"
  assert result.part.sections[0].align == 8
}

test unterminated_data_stays_where_it_is {
  let result = merge.merge([plain("a.o", b"a\0b"), plain("b.o", b"a\0")])?
  assert merged_data(result, 0) == b"a\0"
  assert result.objects[0].sections[1].kind == abi.SHT_PROGBITS
  assert result.objects[0].sections[1].data == b"a\0b"
  assert result.objects[1].sections[1].kind == abi.SHT_NULL
}

test a_size_that_is_not_a_multiple_of_the_entry_size_is_not_merged {
  let odd = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x01\0\0\0\x02\0")
  let odd_strings = section(".rodata.str4.4", STRINGS, 4, 4, b"a\0\0\0b\0")
  let result = merge.merge([unit("a.o", odd, [], []), unit("b.o", odd_strings, [], [])])?
  assert result.part.sections.is_empty()
  assert result.objects[0] == unit("a.o", odd, [], [])
  assert result.objects[1] == unit("b.o", odd_strings, [], [])
}

test a_section_with_relocations_of_its_own_is_not_merged {
  let strings = section(".rodata.str1.1", STRINGS, 1, 1, b"a\0")
  let own = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), strings], 
    symbols: object.columns_of_symbols([nothing(), local("", abi.STT_SECTION, 0, 1)]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [reloc(0, R_64, 1, 0)]]), 
  )
  let result = merge.merge([own, plain("b.o", b"a\0")])?
  assert result.objects[0] == own
  assert merged_data(result, 0) == b"a\0"
}

test sections_that_differ_in_flags_or_entry_size_stay_apart {
  let strings = section(".rodata.str1.1", STRINGS, 1, 1, b"a\0")
  let plain_entries = section(".rodata.str1.1", MERGE_ONLY + 0, 1, 1, b"a\0")
  let other_name = section(".mine", STRINGS, 1, 1, b"a\0")
  let result = merge.merge([unit("a.o", strings, [], []), unit("b.o", plain_entries, [], []), unit("c.o", other_name, [], [])])?
  assert result.part.sections.len() == 3
  assert result.part.sections[2].name == ".mine"
}

test a_relocation_against_a_section_symbol_picks_its_entry_by_addend {
  let first = unit("a.o", section(".rodata.str1.1", STRINGS, 1, 1, b"a\0b\0"), [], [reloc(0, R_64, 1, 2)])
  let second = unit("b.o", section(".rodata.str1.1", STRINGS, 1, 1, b"b\0c\0"), [], [reloc(8, R_64, 1, 3)])
  let result = merge.merge([first, second])?
  assert merged_data(result, 0) == b"c\0b\0a\0"
  # "b" stays at 2; "c" is at 0, and the one byte into it keeps its within-entry offset.
  let left = result.objects[0].relocations[2]
  let right = result.objects[1].relocations[2]
  assert object.relocation_addend(left, 0) == 2
  assert object.relocation_addend(right, 0) == 1
  for index, rewritten in result.objects {
    let entry = result.objects[index].relocations[2]
    let symbol_index = object.relocation_symbol(entry, 0)
    assert object.symbol_kind(rewritten.symbols, symbol_index) == abi.STT_SECTION
    assert object.symbol_bind(rewritten.symbols, symbol_index) == abi.STB_LOCAL
    assert object.symbol_place(rewritten.symbols, symbol_index) == object.InObject(2, merge.FIRST_SECTION)
    assert symbol_index < rewritten.first_global
  }
}

test a_pc_relative_addend_is_read_without_the_distance_to_the_next_instruction {
  let first = instruction_unit("a.o", section(".rodata.str1.1", STRINGS, 1, 1, b"a\0b\0"), [], [reloc(0, R_PC32, 1, 2 - 4)])
  let second = instruction_unit("b.o", section(".rodata.str1.1", STRINGS, 1, 1, b"b\0c\0"), [], [reloc(4, R_PC32, 1, 0 - 4), reloc(8, R_PC32, 1, 2 - 4)])
  let result = merge.merge([first, second])?
  assert object.relocation_addend(result.objects[0].relocations[2], 0) == 2 - 4
  assert object.relocation_addend(result.objects[1].relocations[2], 0) == 2 - 4
  assert object.relocation_addend(result.objects[1].relocations[2], 1) == 0 - 4
}

test pc32_data_can_name_the_only_four_byte_constant {
  let constant = section(".rodata.cst4", MERGE_ONLY, 1, 4, b"\x78\x56\x34\x12")
  let input = unit("switch.o", constant, [], [reloc(0, R_PC32, 1, 0)])
  let result = merge.merge([input])?
  assert merged_data(result, 0) == constant.data
  let moved = result.objects[0]
  let reference = object.relocation_at(moved.relocations[2], 0)
  assert reference == reloc(0, R_PC32, 2, 0)
  assert object.symbol_kind(moved.symbols, reference.symbol) == abi.STT_SECTION
  assert object.symbol_place(moved.symbols, reference.symbol) == object.InObject(1, merge.FIRST_SECTION)
  for outside in [-5, -4, -1, 4] {
    assert is_malformed(merge.merge([unit("bad.o", constant, [], [reloc(0, R_PC32, 1, outside)])]))
  }
}

test explicit_rip_loads_pick_reordered_constants_by_their_folded_offset {
  let constants = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x01\0\0\0\x02\0\0\0\x03\0\0\0\x04\0\0\0")
  let input = instruction_unit("rip.o", constants, [], [
    reloc(0, R_PC32, 1, -4), reloc(4, R_PC32, 1, 0), reloc(8, R_PC32, 1, 4), reloc(12, R_PC32, 1, 8),
    reloc(2, R_64, 1, 4),
  ])
  let result = merge.merge([input])?
  assert merged_data(result, 0) == b"\x02\0\0\0\x04\0\0\0\x01\0\0\0\x03\0\0\0"
  let moved = result.objects[0]
  # The assembler folds the displacement width into the addend; adding it back selects the input offset.
  for index, addend in [4, -4, 8, 0] {
    let reference = object.relocation_at(moved.relocations[2], index)
    assert reference == reloc(index * 4, R_PC32, 2, addend)
    assert object.symbol_kind(moved.symbols, reference.symbol) == abi.STT_SECTION
    assert object.symbol_place(moved.symbols, reference.symbol) == object.InObject(1, merge.FIRST_SECTION)
  }
  # An absolute reference in the same executable section names its offset directly.
  assert object.relocation_at(moved.relocations[2], 4) == reloc(2, R_64, 2, 0)
}

test a_pc_relative_instruction_addend_range_adds_the_displacement {
  let constant = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x78\x56\x34\x12")
  let input = instruction_unit("ok.o", constant, [], [reloc(0, R_PC32, 1, -4)])
  let result = merge.merge([input])?
  assert object.relocation_addend(result.objects[0].relocations[2], 0) == -4
  for outside in [-5, 0] {
    assert is_malformed(merge.merge([instruction_unit("bad.o", constant, [], [reloc(0, R_PC32, 1, outside)])]))
  }
}

test pc32_switch_offsets_and_rip_relative_labels_follow_reordered_constants {
  let constants = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x01\0\0\0\x02\0\0\0\x03\0\0\0\x04\0\0\0")
  let table = section(".rodata.switch", abi.SHF_ALLOC, 4, 0, bytes.zero(16)?)
  let code = section(".text", abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 0, b"\x8b\x05\0\0\0\0")
  let input = object.Object(
    name: "mixed.o", machine: request.Amd64, sections: [null_section(), constants, table, code],
    symbols: object.columns_of_symbols([nothing(), local("", abi.STT_SECTION, 0, 1), local(".Ltwo", 0, 4, 1)]),
    first_global: 3,
    relocations: object.columns_of_relocation_sections([
      [], [], [reloc(0, R_PC32, 1, 0), reloc(4, R_PC32, 1, 4), reloc(8, R_PC32, 1, 9), reloc(12, R_PC32, 1, 12)],
      [reloc(2, R_PC32, 2, -4)],
    ]),
  )
  let result = merge.merge([input])?
  assert merged_data(result, 0) == b"\x02\0\0\0\x04\0\0\0\x01\0\0\0\x03\0\0\0"
  let moved = result.objects[0]
  for index, offset in [8, 0, 13, 4] {
    assert object.relocation_at(moved.relocations[2], index) == reloc(index * 4, R_PC32, 3, offset)
  }
  assert object.symbol_value(moved.symbols, 2) == 0
  assert object.symbol_place(moved.symbols, 2) == object.InObject(1, merge.FIRST_SECTION)
  assert object.relocation_at(moved.relocations[3], 0) == reloc(2, R_PC32, 2, -4)
}

test a_pc_relative_addend_at_the_last_entry_picks_that_entry {
  let four = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x01\0\0\0\x02\0\0\0\x03\0\0\0\x04\0\0\0")
  let other = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"\x05\0\0\0")
  let relocating = unit("a.o", four, [], [reloc(0, R_PC32, 1, 12)])
  let result = merge.merge([unit("b.o", other, [], []), relocating])?
  # The addend 12 names a.o's last entry; adding the distance to the instruction end would push it past the section.
  assert merged_data(result, 0) == b"\x02\0\0\0\x04\0\0\0\x01\0\0\0\x05\0\0\0\x03\0\0\0"
  assert object.relocation_addend(result.objects[1].relocations[2], 0) == 4
}

test a_pc_relative_addend_names_the_entry_it_lands_in {
  let two = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"AAAABBBB")
  let other = section(".rodata.cst4", MERGE_ONLY, 4, 4, b"CCCCDDDD")
  let relocating = unit("a.o", two, [], [reloc(0, R_PC32, 1, 4)])
  let result = merge.merge([unit("b.o", other, [], []), relocating])?
  # "BBBB" moved from 4 to 12; the addend takes the new offset of the entry the old one named.
  assert merged_data(result, 0) == b"DDDDCCCCAAAABBBB"
  assert object.relocation_addend(result.objects[1].relocations[2], 0) == 12
}

test a_symbol_in_a_merged_section_moves_with_its_entry {
  let second = unit("b.o", section(".rodata.str1.1", STRINGS, 1, 1, b"b\0cd\0"), [global("later", 3, 1), global("elsewhere", 4, 2)], [reloc(0, R_64, 2, 1), reloc(8, R_64, 3, 0)])
  let result = merge.merge([plain("a.o", b"a\0b\0"), second])?
  let moved = result.objects[1]
  assert merged_data(result, 0) == b"cd\0b\0a\0"
  # One section symbol was added before the globals.
  assert moved.first_global == 3
  assert object.symbol_name(moved.symbols, 3) == "later"
  assert object.symbol_value(moved.symbols, 3) == 1
  assert object.symbol_place(moved.symbols, 3) == object.InObject(2, merge.FIRST_SECTION)
  assert object.symbol_name(moved.symbols, 4) == "elsewhere"
  assert object.symbol_place(moved.symbols, 4) == object.InSection(2)
  # The addend of a relocation against a named symbol is left alone and the symbol's index follows the shift.
  assert object.relocation_symbol(moved.relocations[2], 0) == 3
  assert object.relocation_addend(moved.relocations[2], 0) == 1
  assert object.relocation_symbol(moved.relocations[2], 1) == 4
}

test a_local_label_moves_and_keeps_its_offset_within_the_entry {
  let labelled = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), section(".rodata.str1.1", STRINGS, 1, 1, b"ab\0")], 
    symbols: object.columns_of_symbols([nothing(), local(".L", 0, 1, 1)]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let result = merge.merge([plain("z.o", b"x\0"), labelled])?
  assert merged_data(result, 0) == b"x\0ab\0"
  let moved = result.objects[1]
  assert object.symbol_value(moved.symbols, 1) == 3
  assert object.symbol_place(moved.symbols, 1) == object.InObject(2, merge.FIRST_SECTION)
  assert moved.first_global == 3
}

test a_symbol_outside_its_section_is_refused {
  let broken = unit("a.o", section(".rodata.str1.1", STRINGS, 1, 1, b"a\0"), [global("end", 2, 1)], [])
  assert is_malformed(merge.merge([broken]))
}

test a_relocation_outside_its_section_is_refused {
  let broken = unit("a.o", section(".rodata.str1.1", STRINGS, 1, 1, b"a\0"), [], [reloc(0, R_64, 1, 7)])
  assert is_malformed(merge.merge([broken]))
}

test objects_without_mergeable_sections_pass_through {
  let ordinary = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), section(".data", ALLOC_DATA, 8, 0, b"12345678")], 
    symbols: object.columns_of_symbols([nothing()]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let result = merge.merge([ordinary])?
  assert result.objects == [ordinary]
  assert result.part.sections.is_empty()
}

test the_same_inputs_give_the_same_objects {
  let inputs = [plain("a.o", b"a\0b\0"), plain("b.o", b"b\0c\0")]
  assert merge.merge(inputs)? == merge.merge(inputs)?
}
