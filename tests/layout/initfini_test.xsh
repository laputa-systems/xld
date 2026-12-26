use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.initfini
use src.linker.boundaries
use src.resolve.symbols

pure array_section(name: Str, size: Int) -> object.Section {
  object.Section(name: name, kind: abi.SHT_INIT_ARRAY, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: b"")
}

pure holder(sections: List[object.Section]) -> object.Object {
  object.Object(name: "t.o",  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[] for _ in sections]))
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

test standard_names_are_defined_when_referenced_or_complete_and_missing_arrays_are_empty {
  let unit = {...holder([array_section(".init_array", 8)]), symbols: object.columns_of_symbols([reference("__init_array_start"), reference("__fini_array_start"), reference("_end"), reference("unrelated")])}
  let part = boundaries.part([unit], {})
  var by_name: Map[object.Symbol] = {}
  for symbol in part.symbols { by_name[symbol.name] = symbol }
  assert by_name["__init_array_start"].place == object.ChunkStart(".init_array")
  assert by_name["__fini_array_start"].place == object.Absolute
  assert by_name["_end"].place == object.ImageEnd
  assert "__ehdr_start" not in by_name
  let full = boundaries.part([unit], {}, false, true)
  var everyone: Map[object.Symbol] = {}
  for symbol in full.symbols { everyone[symbol.name] = symbol }
  assert everyone["_end"].place == object.ImageEnd
  assert everyone["end"].place == object.ImageEnd
  assert everyone["__ehdr_start"].place == object.ImageStart
  assert everyone["__init_array_start"].place == object.ChunkStart(".init_array")
  assert boundaries.part([unit], {end: plan.Site(object: 0, symbol: 3)}, false, true).symbols.len() == full.symbols.len() - 1
}

test start_stop_sanitizes_section_names_and_protected_exports_them {
  let plain_section = object.Section(name: ".caf\xc3\xa9", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let unit = holder([plain_section])
  let boundary_names = [symbol.name for symbol in boundaries.part([unit], {}, false, true).symbols if symbol.name.starts_with("__start_") or symbol.name.starts_with("__stop_")]
  assert boundary_names.is_empty()
  let started = boundaries.part([unit], {}, false, true, true, false)
  let started_names = [symbol.name for symbol in started.symbols if symbol.name.starts_with("__start_") or symbol.name.starts_with("__stop_")]
  assert started_names == ["__start_caf__", "__stop_caf__"]
  let first = [symbol for symbol in started.symbols if symbol.name == "__start_caf__"][0]
  let second = [symbol for symbol in started.symbols if symbol.name == "__stop_caf__"][0]
  assert first.visibility == 2 and second.visibility == 2
  assert first.place == object.ChunkStart(".caf\xc3\xa9")
  assert second.place == object.ChunkEnd(".caf\xc3\xa9")
  let protected_part = boundaries.part([unit], {}, false, true, true, true)
  assert [symbol.visibility for symbol in protected_part.symbols if symbol.name == "__start_caf__"] == [0]
  let referenced = {...unit, symbols: object.columns_of_symbols([object.Symbol(name: "__start_caf__", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)]), first_global: 0}
  let found = [symbol for symbol in boundaries.part([referenced], {}, false, true, true, false).symbols if symbol.name == "__start_caf__"]
  assert found.len() == 1
  assert found[0].place == object.ChunkStart(".caf\xc3\xa9")
  let identifier = holder([object.Section(name: "items", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")])
  let identifier_names = [symbol.name for symbol in boundaries.part([identifier], {}, false, true).symbols if symbol.name.starts_with("__start_") or symbol.name.starts_with("__stop_")]
  assert identifier_names == ["__start_items", "__stop_items"]
}

pure global(name: Str, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)
}

test synthetic_symbols_override_input_definitions_except_end_etext_edata_and_dso_handle {
  let foo = object.Section(name: "foo", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: 1, link: 0, info: 0, data: b"x")
  let unit = object.Object(
    name: "t.o",  machine: request.Amd64, 
    sections: [object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""), array_section(".init_array", 8), foo], 
    symbols: object.columns_of_symbols([
      global("__ehdr_start", object.InSection(1)), global("_end", object.InSection(1)),
      global("__start_foo", object.InSection(2)), global("end", object.InSection(2)),
      global("__dso_handle", object.InSection(2)),
    ]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let over = boundaries.overridden([unit])
  let places = [symbol.place for symbol in object.symbols_of(over[0].symbols)]
  assert places[0] is object.Undefined and places[1] is object.Undefined and places[2] is object.Undefined
  assert places[3] is object.InSection(_) and places[4] is object.InSection(_)
  let sites = symbols.resolve(over)?.sites
  let part = boundaries.part(over, sites, false, true)
  let names = [symbol.name for symbol in part.symbols]
  assert "__ehdr_start" in names and "_end" in names and "__start_foo" in names and "__stop_foo" in names
  assert "end" not in names and "__dso_handle" not in names
  let ehdr = [symbol for symbol in part.symbols if symbol.name == "__ehdr_start"][0]
  assert ehdr.visibility == 2 and ehdr.place == object.ImageStart
}
