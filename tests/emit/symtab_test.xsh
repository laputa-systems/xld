use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.late
use src.emit.sections
use src.emit.strtab
use src.emit.symbols

const NO_DATA = b""

pure section(name: Str, kind: Int, size: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: abi.SHF_ALLOC, align: 1, entry_size: 0, size: size, link: 0, info: 0, data: NO_DATA)
}

pure symbol(name: Str, bind: Int, kind: Int, visibility: Int, place: object.Place, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 4, bind: bind, kind: kind, visibility: visibility, place: place)
}

pure unit(name: Str, symbols: List[object.Symbol], first_global: Int) -> object.Object {
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0), section(".text", abi.SHT_PROGBITS, 16), section(".data", abi.SHT_PROGBITS, 16)], 
    symbols: object.columns_of_symbols(symbols), 
    first_global: first_global, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
}

pure null_symbol() -> object.Symbol {
  symbol("", abi.STB_LOCAL, 0, 0, object.Undefined, 0)
}

# Two objects, each with .text at 4096 + 16 * object and .data at 8192 + 16 * object, in chunks .text and .data.
pure fixture() -> plan.Resolution {
  let first = unit("a.o", [
    null_symbol(),
    symbol("a.c", abi.STB_LOCAL, 4, 0, object.Absolute, 0),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, object.InSection(1), 0),
    symbol(".Lskipped", abi.STB_LOCAL, 0, 0, object.InSection(1), 2),
    symbol("helper", abi.STB_LOCAL, 2, 0, object.InSection(1), 4),
    symbol("main", abi.STB_GLOBAL, 2, 0, object.InSection(1), 0),
    symbol("shared", abi.STB_WEAK, 1, 0, object.InSection(2), 0),
    symbol("internal_only", abi.STB_GLOBAL, 1, 2, object.InSection(2), 8),
    symbol("missing", abi.STB_WEAK, 0, 0, object.Undefined, 0),
    symbol("required", abi.STB_GLOBAL, 0, 0, object.Undefined, 0),
  ], 5)
  let second = unit("b.o", [
    null_symbol(),
    symbol("helper", abi.STB_LOCAL, 2, 0, object.InSection(1), 4),
    symbol("shared", abi.STB_GLOBAL, 1, 0, object.InSection(2), 0),
    symbol("missing", abi.STB_WEAK, 0, 0, object.Undefined, 0),
    symbol("required", abi.STB_GLOBAL, 2, 0, object.InSection(1), 8),
  ], 2)
  plan.Resolution(objects: [first, second], sites: {
    main: plan.Site(object: 0, symbol: 5),
    shared: plan.Site(object: 1, symbol: 2),
    internal_only: plan.Site(object: 0, symbol: 7),
    required: plan.Site(object: 1, symbol: 4),
  })
}

pure layout_of() -> plan.Layout {
  plan.Layout(
    chunks: [
      plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, address: 4096, offset: 4096, size: 32, pieces: [plan.Piece(object: 0, section: 1, offset: 0), plan.Piece(object: 1, section: 1, offset: 16)]),
      plan.Chunk(name: ".data", kind: abi.SHT_PROGBITS, flags: 3, align: 8, address: 8192, offset: 8192, size: 32, pieces: [plan.Piece(object: 0, section: 2, offset: 0), plan.Piece(object: 1, section: 2, offset: 16)]),
    ],
    segments: [],
    addresses: [[null, 4096, 8192], [null, 4112, 8208]],
    file_size: 8224,
  )
}

pure word(table: Bytes, index: Int, at: Int, width: Int) -> Int {
  bytes.unpack_le(table, width: width, offset: index * 24 + at) ?? -1
}

pure header_word(table: Bytes, index: Int, at: Int, width: Int) -> Int {
  bytes.unpack_le(table, width: width, offset: index * 64 + at) ?? -1
}

pure name_at(strings: Bytes, offset: Int) -> Str {
  let end = strings.find(b"\0", start: offset) ?? offset
  strings[offset..end].utf8() ?? "?"
}

test string_table_shares_whole_strings_only {
  let table = strtab.build(["main", "", "mainly", "main"])
  assert table.data == b"\0main\0mainly\0"
  assert strtab.offset(table, "main") == 1
  assert strtab.offset(table, "mainly") == 6
  assert strtab.offset(table, "") == 0
}

test symbol_table_orders_locals_then_globals_with_final_addresses {
  let tables = symbols.build(fixture(), layout_of())?
  let table = tables.symtab
  let names = [name_at(tables.strtab, word(table, index, 0, 4)) for index in range(table.len() / 24)]
  # The null symbol is followed by section symbols for both .text, .data and the three tables.
  # The hidden global is written local, after the object's own locals.
  assert names == ["", "", "", "", "", "", "a.c", "helper", "internal_only", "helper", "main", "missing", "shared", "required"], names.join(",")
  assert tables.first_global == 10
  assert word(table, 0, 0, 8) == 0
  for index in range(5) {
    assert word(table, 1 + index, 4, 1) == abi.STT_SECTION
    assert word(table, 1 + index, 6, 2) == 1 + index
  }
  assert word(table, 1, 8, 8) == 4096
  assert word(table, 2, 8, 8) == 8192
  assert word(table, 3, 8, 8) == 0
  assert word(table, 4, 8, 8) == 0
  assert word(table, 5, 8, 8) == 0
  assert word(table, 6, 6, 2) == abi.SHN_ABS
  assert word(table, 7, 8, 8) == 4100
  assert word(table, 7, 6, 2) == 1
  assert word(table, 8, 8, 8) == 8200
  assert word(table, 8, 4, 1) == 1
  assert word(table, 9, 8, 8) == 4116
  assert word(table, 10, 8, 8) == 4096
  assert word(table, 10, 4, 1) == 18
  assert word(table, 11, 6, 2) == 0
  assert word(table, 11, 4, 1) == 32
  assert word(table, 12, 6, 2) == 2
  assert word(table, 12, 8, 8) == 8208
  assert word(table, 13, 8, 8) == 4120
}

test section_header_table_names_every_chunk_and_the_tables {
  let tables = sections.Tables(symtab: b"\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0", strtab: b"\0", first_global: 1)
  let tail = sections.tail(layout_of(), tables, 8222)?
  assert tail.count == 6
  assert tail.names_index == 5
  assert tail.table_offset % 8 == 0
  let base = tail.table_offset - 8222
  assert tail.data.len() == base + 6 * 64
  let table = tail.data[base..]
  assert header_word(table, 0, 4, 4) == abi.SHT_NULL
  assert header_word(table, 1, 4, 4) == abi.SHT_PROGBITS
  assert header_word(table, 1, 16, 8) == 4096
  assert header_word(table, 2, 8, 8) == 3
  assert header_word(table, 3, 4, 4) == abi.SHT_SYMTAB
  assert header_word(table, 3, 40, 4) == 4
  assert header_word(table, 3, 44, 4) == 1
  assert header_word(table, 3, 56, 8) == 24
  assert header_word(table, 4, 4, 4) == abi.SHT_STRTAB
  assert header_word(table, 5, 4, 4) == abi.SHT_STRTAB
  assert header_word(table, 3, 24, 8) == 8224
  assert header_word(table, 4, 24, 8) == 8248
  assert header_word(table, 5, 24, 8) == 8249
}

test an_absolute_symbol_above_2_63_keeps_its_word_bits {
  let one = unit("a.o", [
    null_symbol(),
    symbol("high", abi.STB_GLOBAL, 1, 0, object.Absolute, -1),
  ], 1)
  let resolved = plan.Resolution(objects: [one], sites: {high: plan.Site(object: 0, symbol: 1)})
  let layout = plan.Layout(chunks: [], segments: [], addresses: [[]], file_size: 0)
  let tables = symbols.build(resolved, layout)?
  assert tables.symtab.len() == 120
  assert tables.symtab.slice(4 * 24 + 8, length: 8) == b"\xff\xff\xff\xff\xff\xff\xff\xff"
  assert word(tables.symtab, 4, 8, 8) == -1
}

test stripping_leaves_only_the_name_table {
  let tail = sections.tail(layout_of(), null, 8222)?
  assert tail.count == 4
  assert tail.names_index == 3
}

test extended_section_numbering_uses_section_zero_and_symtab_shndx {
  let chunk = plan.Chunk(name: ".x", kind: abi.SHT_PROGBITS, flags: 2, align: 1, address: 0, offset: 0, size: 0, pieces: [])
  let many = plan.Layout(chunks: [chunk for _ in range(65280)], segments: [], addresses: [], file_size: 0)
  let resolution = plan.Resolution(objects: [], sites: {})
  let tables = symbols.build(resolution, many)?
  assert tables.xindex.len() == tables.symtab.len() / 24
  assert tables.xindex[0] == 0
  assert tables.xindex[65280] == 65280
  let raw = tables.symtab.slice(65280 * 24, length: 24)
  assert (bytes.unpack_le(raw, 2, offset: 6) ?? -1) == abi.SHN_XINDEX
  let tail = sections.tail(many, tables, 0)?
  assert tail.count == 65285
  assert tail.names_index == 65283
  let table = tail.data[tail.table_offset..]
  assert header_word(table, 0, 32, 8) == 65285
  assert header_word(table, 0, 40, 4) == 65283
  let symtab_shndx = 65284
  assert header_word(table, symtab_shndx, 4, 4) == abi.SHT_SYMTAB_SHNDX
  assert header_word(table, symtab_shndx, 32, 8) == tables.symtab.len() / 24 * 4
  assert header_word(table, symtab_shndx, 40, 4) == 65281
  assert header_word(table, symtab_shndx, 48, 8) == 4
  assert header_word(table, symtab_shndx, 56, 8) == 4
  let stripped = sections.tail(many, null, 0)?
  assert stripped.count == 65282
  assert stripped.names_index == 65281
  let stripped_table = stripped.data[stripped.table_offset..]
  assert header_word(stripped_table, 0, 32, 8) == 65282
  assert header_word(stripped_table, 0, 40, 4) == 65281
  let fits = plan.Layout(chunks: [chunk for _ in range(65277)], segments: [], addresses: [], file_size: 0)
  let small = sections.tail(fits, null, 0)?
  assert small.count == 65279
  let small_table = small.data[small.table_offset..]
  assert header_word(small_table, 0, 32, 8) == 0
  assert header_word(small_table, 0, 40, 4) == 0
}


test a_dynamic_symbol_in_a_section_past_the_limit_is_refused_by_name {
  let many_chunks = [plan.Chunk(name: ".x", kind: abi.SHT_PROGBITS, flags: 2, align: 1, address: 0, offset: 0, size: 0, pieces: [plan.Piece(object: 0, section: 1, offset: 0)]) for _ in range(65279)]
  var chunks = many_chunks
  chunks += [plan.Chunk(name: ".late", kind: abi.SHT_PROGBITS, flags: 2, align: 1, address: 0, offset: 0, size: 0, pieces: [plan.Piece(object: 0, section: 2, offset: 0)])]
  chunks += [plan.Chunk(name: ".dynsym", kind: 11, flags: 2, align: 8, address: 0, offset: 0, size: 24, pieces: [plan.Piece(object: 1, section: 1, offset: 0)])]
  let input = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0), section(".text", abi.SHT_PROGBITS, 16), section(".late", abi.SHT_PROGBITS, 16)], 
    symbols: object.columns_of_symbols([null_symbol(), symbol("late", abi.STB_GLOBAL, 2, 0, object.InSection(2), 0)]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let linker = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0), object.Section(name: ".dynsym", kind: 11, flags: abi.SHF_ALLOC, align: 8, entry_size: 24, size: 48, link: 0, info: 0, data: b"")], 
    symbols: object.columns_of_symbols([null_symbol(), symbol("late", abi.STB_GLOBAL, 2, 0, object.Undefined, 0)]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 8, kind: 1, symbol: 1, addend: 0)]]), 
  )
  let resolution = plan.Resolution(objects: [input, linker], sites: {late: plan.Site(object: 0, symbol: 1)})
  let layout = plan.Layout(chunks: chunks, segments: [], addresses: [[null, 0, 0], [null, 0]], file_size: 0)
  assert late.dynsym_over_limit(resolution, layout)? == true
  let early = {plan.Layout(chunks: [chunks[0], chunks[65279], chunks[65280]], segments: [], addresses: [[null, 0, 0], [null, 0]], file_size: 0)}
  assert late.dynsym_over_limit(resolution, early)? == false
}
