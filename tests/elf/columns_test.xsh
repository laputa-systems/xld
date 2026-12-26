use src.contracts.object
use src.elf.columns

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
  let table = columns.columns_of_symbols(entries)
  assert columns.symbol_count(table) == entries.len()
  let back = columns.symbols_of(table)
  assert back == entries
  for index in range(entries.len()) {
    assert columns.symbol_at(table, index) == entries[index]
    assert columns.symbol_bind(table, index) == entries[index].bind
    assert columns.symbol_kind(table, index) == entries[index].kind
    assert columns.symbol_visibility(table, index) == entries[index].visibility
    assert columns.symbol_variant_pcs(table, index) == entries[index].variant_pcs
    assert columns.symbol_place(table, index) == entries[index].place
    assert columns.symbol_discarded_from(table, index) == entries[index].discarded_from
  }
}

test relocations_round_trip_through_columns {
  let entries = sample_relocations()
  let table = columns.columns_of_relocations(entries)
  assert columns.relocation_count(table) == entries.len()
  let back = columns.relocations_of(table)
  assert back == entries
  for index in range(entries.len()) {
    assert columns.relocation_at(table, index) == entries[index]
  }
}
