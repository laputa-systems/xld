use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.elf.object as reader
use tests.elf.build

pure places() -> List[object.Place] {
  [
    object.Undefined,
    object.Absolute,
    object.Common,
    object.InSection(3),
    object.InObject(7, 2),
    object.ChunkStart(".text"),
    object.ChunkEnd(".data"),
    object.ChunkSize(".bss"),
    object.ImageStart,
    object.ImageEnd,
    object.TextEnd,
    object.DataEnd,
    object.BssStart,
    object.OrderSymbol(".text.start"),
    object.PhysChunkStart(".text"),
    object.PhysChunkEnd(".data"),
    object.TlsBlockStart,
  ]
}

pure sample_symbols() -> List[object.Symbol] {
  var entries: List[object.Symbol] = []
  for index, place in places() {
    entries += [object.Symbol(
      name: f"symbol{index}",
      value: index * 16,
      size: index * 4,
      bind: index % 16,
      kind: (index * 3) % 16,
      visibility: index % 4,
      place: place,
      suffix: if index % 5 == 0 { f"@@V{index}" } else { "" },
      variant_pcs: index % 3 == 0,
      discarded_from: if index % 7 == 0 { index } else { null },
    )]
  }
  entries
}

pure sample_relocations() -> List[object.Relocation] {
  var entries: List[object.Relocation] = []
  for index in range(64) {
    entries += [object.Relocation(
      offset: index * 8 + 1,
      kind: index % 16,
      symbol: (index * 5) % 32,
      addend: index - 16,
      source: if index % 4 == 0 {
        object.SourceRelocation(offset: index, kind: (index + 1) % 16, symbol: index % 8, addend: -index)
      } else {
        null
      },
    )]
  }
  entries
}

test symbols_round_trip_through_columns {
  let entries = sample_symbols()
  let table = object.columns_of_symbols(entries)
  assert object.symbol_count(table) == entries.len()
  let back = object.symbols_of(table)
  assert back == entries
  for index in range(entries.len()) {
    assert object.symbol_at(table, index) == entries[index]
    assert object.symbol_bind(table, index) == entries[index].bind
    assert object.symbol_kind(table, index) == entries[index].kind
    assert object.symbol_visibility(table, index) == entries[index].visibility
    assert object.symbol_variant_pcs(table, index) == entries[index].variant_pcs
    assert object.symbol_place(table, index) == entries[index].place
    assert object.symbol_discarded_from(table, index) == entries[index].discarded_from
  }
}

test relocations_round_trip_through_columns {
  let entries = sample_relocations()
  let table = object.columns_of_relocations(entries)
  assert object.relocation_count(table) == entries.len()
  let back = object.relocations_of(table)
  assert back == entries
  for index in range(entries.len()) {
    assert object.relocation_at(table, index) == entries[index]
  }
}

test slices_and_concatenations_keep_every_column {
  let entries = sample_symbols()
  let table = object.columns_of_symbols(entries)
  let left = object.slice_symbols(table, 0, 5)
  let right = object.slice_symbols(table, 5, entries.len())
  assert object.symbols_of(object.concat_symbols(left, right)) == entries
  let relocations = sample_relocations()
  let first = object.columns_of_relocations(relocations[0..7])
  let second = object.columns_of_relocations(relocations[7..])
  let joined = object.concat_relocations(first, second)
  assert object.relocations_of(joined) == relocations
}

test updates_replace_only_the_edited_entries {
  let entries = sample_symbols()
  let table = object.columns_of_symbols(entries)
  let edited = {...entries[4], name: "changed", place: object.Undefined, suffix: "", discarded_from: null}
  let updated = object.update_symbols(table, [object.SymbolEdit(index: 4, entry: edited)])
  assert object.symbol_at(updated, 4) == edited
  assert object.symbol_count(updated) == entries.len()
  for index in range(entries.len()) {
    if index != 4 { assert object.symbol_at(updated, index) == entries[index] }
  }
  let relocs = sample_relocations()
  let reloc_table = object.columns_of_relocations(relocs)
  let changed = object.Relocation(offset: 3, kind: 9, symbol: 2, addend: 7)
  let relocated = object.update_relocations(reloc_table, [object.RelocationEdit(index: 2, entry: changed)])
  assert object.relocation_at(relocated, 2) == changed
  for index in range(relocs.len()) {
    if index != 2 { assert object.relocation_at(relocated, index) == relocs[index] }
  }
}

pure limits() -> request.Limits {
  request.Limits()
}

pure replaced(spec: build.Spec, index: Int, section: build.Section) -> build.Spec {
  {...spec, sections: [if at == index { section } else { spec.sections[at] } for at in range(spec.sections.len())]}
}

pure crel_section(data: Bytes) -> build.Section {
  build.Section(name: b".rela.text", kind: 1073741844, flags: 64, align: 8, link: 5, info: 1, data: data)
}

pure sample_symbol_records() -> List[object.Symbol] {
  [
    object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined),
    object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 3, visibility: 0, place: object.InSection(3)),
    object.Symbol(name: "main", value: 0, size: 16, bind: 1, kind: 2, visibility: 0, place: object.InSection(1)),
    object.Symbol(name: "puts", value: 0, size: 0, bind: 1, kind: 0, visibility: 0, place: object.Undefined),
  ]
}

pure sample_relocation_records() -> List[List[object.Relocation]] {
  [
    [],
    [object.Relocation(offset: 4, kind: 4, symbol: 3, addend: -4)],
    [],
    [],
    [],
    [],
    [],
    [],
  ]
}

test parser_materializes_the_sample_records {
  let data = build.file(build.sample_spec(false)).data
  let parsed = reader.parse("t.o", data, limits())?
  assert parsed.name == "t.o"
  assert parsed.machine == request.Amd64
  assert parsed.sections.len() == 8
  assert parsed.first_global == 2
  assert object.symbols_of(parsed.symbols) == sample_symbol_records()
  assert [object.relocations_of(group) for group in parsed.relocations] == sample_relocation_records()
  assert parsed.groups == [object.Group(signature: "main", comdat: true, members: [1, 2])]
  assert !parsed.is_rust
}

test parser_materializes_the_sample_records_from_crel {
  let spec = build.sample_spec(false)
  let data = build.file(replaced(spec, 1, crel_section(b"\x0c\x27\x03\x04\x7c"))).data
  let parsed = reader.parse("t.o", data, limits())?
  assert object.symbols_of(parsed.symbols) == sample_symbol_records()
  assert [object.relocations_of(group) for group in parsed.relocations] == sample_relocation_records()
  assert parsed.sections[2].kind == abi.SHT_RELA
}
