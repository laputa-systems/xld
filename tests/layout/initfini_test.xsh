use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.initfini
use src.linker.boundaries

pure array_section(name: Str, size: Int) -> object.Section {
  object.Section(name: name, kind: abi.SHT_INIT_ARRAY, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: b"")
}

pure holder(sections: List[object.Section]) -> object.Object {
  object.Object(name: "t.o", machine: request.Amd64, sections: sections, symbols: [], first_global: 0, relocations: [[] for _ in sections])
}

pure chunk_of(count: Int) -> plan.Chunk {
  plan.Chunk(name: ".init_array", kind: abi.SHT_INIT_ARRAY, flags: 3, align: 8, address: 0, offset: 0, size: count * 8, pieces: [plan.Piece(object: 0, section: index, offset: index * 8) for index in range(count)])
}

test members_are_ordered_by_numeric_suffix_and_unnumbered_come_last {
  let unit = holder([array_section(".init_array", 8), array_section(".init_array.200", 8), array_section(".init_array.101", 8), array_section(".init_array.x", 8), array_section(".init_array.101", 8)])
  let sorted = initfini.ordered(chunk_of(5), [unit])
  assert [piece.section for piece in sorted.pieces] == [2, 4, 1, 0, 3]
  assert [piece.offset for piece in sorted.pieces] == [0, 8, 16, 24, 32]
  assert sorted.size == 40
}

test array_names_follow_the_section_type_or_the_name {
  assert initfini.output_name(".init_array.5", abi.SHT_PROGBITS) == ".init_array"
  assert initfini.output_name(".weird", abi.SHT_FINI_ARRAY) == ".fini_array"
  assert initfini.output_name(".preinit_array", abi.SHT_PROGBITS) == ".preinit_array"
  assert initfini.output_name(".init_arrayx", abi.SHT_PROGBITS) == null
}

test other_chunks_keep_their_order {
  let plain = plan.Chunk(name: ".data", kind: abi.SHT_PROGBITS, flags: 3, align: 8, address: 0, offset: 0, size: 8, pieces: [])
  assert initfini.ordered(plain, []) == plain
}

pure reference(name: Str) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
}

test standard_names_are_defined_only_when_referenced_and_missing_arrays_are_empty {
  let unit = {...holder([array_section(".init_array", 8)]), symbols: [reference("__init_array_start"), reference("__init_array_end"), reference("__fini_array_start"), reference("_end"), reference("__ehdr_start"), reference("unrelated")]}
  let part = boundaries.part([unit], {})
  let places = [symbol.place for symbol in part.symbols]
  assert [symbol.name for symbol in part.symbols] == ["__init_array_start", "__init_array_end", "__fini_array_start", "_end", "__ehdr_start"]
  assert places[0] == object.ChunkStart(".init_array")
  assert places[1] == object.ChunkEnd(".init_array")
  assert places[2] == object.Absolute
  assert places[3] == object.ImageEnd
  assert places[4] == object.ImageStart
  assert boundaries.part([unit], {_end: plan.Site(object: 0, symbol: 3)}).symbols.len() == 4
}

test start_stop_sanitizes_section_names_and_protected_exports_them {
  let plain_section = object.Section(name: ".caf\xc3\xa9", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let unit = holder([plain_section])
  assert boundaries.part([unit], {}).symbols.is_empty()
  let started = boundaries.part([unit], {}, true, false)
  assert [symbol.name for symbol in started.symbols] == ["__start_caf__", "__stop_caf__"]
  assert [symbol.visibility for symbol in started.symbols] == [2, 2]
  assert started.symbols[0].place == object.ChunkStart(".caf\xc3\xa9")
  assert started.symbols[1].place == object.ChunkEnd(".caf\xc3\xa9")
  let protected_part = boundaries.part([unit], {}, true, true)
  assert [symbol.visibility for symbol in protected_part.symbols] == [0, 0]
  let identifier = holder([object.Section(name: "items", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")])
  assert [symbol.name for symbol in boundaries.part([identifier], {}).symbols] == ["__start_items", "__stop_items"]
}
