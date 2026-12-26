##! Experimental columnar symbol and relocation tables over dense scalar lists.
##! A table keeps one dense scalar column per numeric field and side lists for text; `symbol_at` and
##! `relocation_at` materialize the contract records, and the field accessors read a column without one.

use src.contracts.object

const PLACE_UNDEFINED = 0
const PLACE_ABSOLUTE = 1
const PLACE_COMMON = 2
const PLACE_IN_SECTION = 3
const PLACE_IN_OBJECT = 4
const PLACE_CHUNK_START = 5
const PLACE_CHUNK_END = 6
const PLACE_CHUNK_SIZE = 7
const PLACE_IMAGE_START = 8
const PLACE_IMAGE_END = 9
const PLACE_TEXT_END = 10
const PLACE_DATA_END = 11
const PLACE_BSS_START = 12
const PLACE_ORDER_SYMBOL = 13
const PLACE_PHYS_CHUNK_START = 14
const PLACE_PHYS_CHUNK_END = 15
const PLACE_TLS_BLOCK_START = 16

## Symbols in columnar form. `flags` packs bind, kind, visibility, variant_pcs and the place tag;
## `sections` and `subsections` hold the place's numeric payloads (-1 when unused) and `labels` its
## text payload ("" when unused). `discarded` holds -1 for a null `discarded_from`.
export type Symbols = {
  names: List[Str],
  values: List[Int],
  sizes: List[Int],
  flags: List[Int],
  sections: List[Int],
  subsections: List[Int],
  labels: List[Str],
  suffixes: List[Str],
  discarded: List[Int],
}

## Relocations in columnar form. `sources` holds -1 for no source relocation, otherwise the index into
## the four `source_*` columns.
export type Relocations = {
  offsets: List[Int],
  kinds: List[Int],
  symbols: List[Int],
  addends: List[Int],
  sources: List[Int],
  source_offsets: List[Int],
  source_kinds: List[Int],
  source_symbols: List[Int],
  source_addends: List[Int],
}

pure packed(bind: Int, kind: Int, visibility: Int, variant: Bool, tag: Int) -> Int {
  bind + kind * 16 + visibility * 256 + (if variant { 1 } else { 0 }) * 1024 + tag * 2048
}

type Parts = {tag: Int, section: Int, subsection: Int, label: Str}

pure place_parts(place: object.Place) -> Parts {
  match place {
    object.Undefined => Parts(tag: PLACE_UNDEFINED, section: -1, subsection: -1, label: "")
    object.Absolute => Parts(tag: PLACE_ABSOLUTE, section: -1, subsection: -1, label: "")
    object.Common => Parts(tag: PLACE_COMMON, section: -1, subsection: -1, label: "")
    object.InSection(section) => Parts(tag: PLACE_IN_SECTION, section: section, subsection: -1, label: "")
    object.InObject(at, section) => Parts(tag: PLACE_IN_OBJECT, section: at, subsection: section, label: "")
    object.ChunkStart(label) => Parts(tag: PLACE_CHUNK_START, section: -1, subsection: -1, label: label)
    object.ChunkEnd(label) => Parts(tag: PLACE_CHUNK_END, section: -1, subsection: -1, label: label)
    object.ChunkSize(label) => Parts(tag: PLACE_CHUNK_SIZE, section: -1, subsection: -1, label: label)
    object.ImageStart => Parts(tag: PLACE_IMAGE_START, section: -1, subsection: -1, label: "")
    object.ImageEnd => Parts(tag: PLACE_IMAGE_END, section: -1, subsection: -1, label: "")
    object.TextEnd => Parts(tag: PLACE_TEXT_END, section: -1, subsection: -1, label: "")
    object.DataEnd => Parts(tag: PLACE_DATA_END, section: -1, subsection: -1, label: "")
    object.BssStart => Parts(tag: PLACE_BSS_START, section: -1, subsection: -1, label: "")
    object.OrderSymbol(label) => Parts(tag: PLACE_ORDER_SYMBOL, section: -1, subsection: -1, label: label)
    object.PhysChunkStart(label) => Parts(tag: PLACE_PHYS_CHUNK_START, section: -1, subsection: -1, label: label)
    object.PhysChunkEnd(label) => Parts(tag: PLACE_PHYS_CHUNK_END, section: -1, subsection: -1, label: label)
    object.TlsBlockStart => Parts(tag: PLACE_TLS_BLOCK_START, section: -1, subsection: -1, label: "")
  }
}

pure place_of(tag: Int, section: Int, subsection: Int, label: Str) -> object.Place {
  if tag == PLACE_ABSOLUTE { return object.Absolute }
  if tag == PLACE_COMMON { return object.Common }
  if tag == PLACE_IN_SECTION { return object.InSection(section) }
  if tag == PLACE_IN_OBJECT { return object.InObject(section, subsection) }
  if tag == PLACE_CHUNK_START { return object.ChunkStart(label) }
  if tag == PLACE_CHUNK_END { return object.ChunkEnd(label) }
  if tag == PLACE_CHUNK_SIZE { return object.ChunkSize(label) }
  if tag == PLACE_IMAGE_START { return object.ImageStart }
  if tag == PLACE_IMAGE_END { return object.ImageEnd }
  if tag == PLACE_TEXT_END { return object.TextEnd }
  if tag == PLACE_DATA_END { return object.DataEnd }
  if tag == PLACE_BSS_START { return object.BssStart }
  if tag == PLACE_ORDER_SYMBOL { return object.OrderSymbol(label) }
  if tag == PLACE_PHYS_CHUNK_START { return object.PhysChunkStart(label) }
  if tag == PLACE_PHYS_CHUNK_END { return object.PhysChunkEnd(label) }
  if tag == PLACE_TLS_BLOCK_START { return object.TlsBlockStart }
  object.Undefined
}

## The number of symbols in the table.
export pure symbol_count(table: Symbols) -> Int { table.values.len() }

## The symbol's bind code, `st_info / 16`.
export pure symbol_bind(table: Symbols, index: Int) -> Int { table.flags[index] % 16 }
## The symbol's kind code, `st_info % 16`.
export pure symbol_kind(table: Symbols, index: Int) -> Int { (table.flags[index] / 16) % 16 }
## The symbol's visibility, `st_other % 4`.
export pure symbol_visibility(table: Symbols, index: Int) -> Int { (table.flags[index] / 256) % 4 }
## Whether the symbol carries the AArch64 STO_AARCH64_VARIANT_PCS bit.
export pure symbol_variant_pcs(table: Symbols, index: Int) -> Bool { (table.flags[index] / 1024) % 2 == 1 }
## The symbol's place, materialized from the place columns.
export pure symbol_place(table: Symbols, index: Int) -> object.Place {
  let flags = table.flags[index]
  place_of(flags / 2048, table.sections[index], table.subsections[index], table.labels[index])
}
## The object whose prevailing COMDAT group replaced this symbol's section, or null.
export pure symbol_discarded_from(table: Symbols, index: Int) -> Int? {
  let owner = table.discarded[index]
  if owner < 0 { null } else { owner }
}

## The symbol at index, materialized as the contract record.
export pure symbol_at(table: Symbols, index: Int) -> object.Symbol {
  object.Symbol(
    name: table.names[index],
    value: table.values[index],
    size: table.sizes[index],
    bind: symbol_bind(table, index),
    kind: symbol_kind(table, index),
    visibility: symbol_visibility(table, index),
    place: symbol_place(table, index),
    suffix: table.suffixes[index],
    variant_pcs: symbol_variant_pcs(table, index),
    discarded_from: symbol_discarded_from(table, index),
  )
}

## Builds columnar symbol storage from contract records.
export pure columns_of_symbols(entries: List[object.Symbol]) -> Symbols {
  var names: List[Str] = []
  var values: List[Int] = []
  var sizes: List[Int] = []
  var flags: List[Int] = []
  var sections: List[Int] = []
  var subsections: List[Int] = []
  var labels: List[Str] = []
  var suffixes: List[Str] = []
  var discarded: List[Int] = []
  for entry in entries {
    let parts = place_parts(entry.place)
    names += [entry.name]
    values += [entry.value]
    sizes += [entry.size]
    flags += [packed(entry.bind, entry.kind, entry.visibility, entry.variant_pcs, parts.tag)]
    sections += [parts.section]
    subsections += [parts.subsection]
    labels += [parts.label]
    suffixes += [entry.suffix]
    discarded += [entry.discarded_from ?? -1]
  }
  Symbols(
    names: names,
    values: values,
    sizes: sizes,
    flags: flags,
    sections: sections,
    subsections: subsections,
    labels: labels,
    suffixes: suffixes,
    discarded: discarded,
  )
}

## Materializes the table back into contract records.
export pure symbols_of(table: Symbols) -> List[object.Symbol] {
  var entries: List[object.Symbol] = []
  for index in range(symbol_count(table)) {
    entries += [symbol_at(table, index)]
  }
  entries
}

## The number of relocations in the table.
export pure relocation_count(table: Relocations) -> Int { table.offsets.len() }

## The relocation at index, materialized as the contract record.
export pure relocation_at(table: Relocations, index: Int) -> object.Relocation {
  let source_index = table.sources[index]
  var source: object.SourceRelocation? = null
  if source_index >= 0 {
    source = object.SourceRelocation(
      offset: table.source_offsets[source_index],
      kind: table.source_kinds[source_index],
      symbol: table.source_symbols[source_index],
      addend: table.source_addends[source_index],
    )
  }
  object.Relocation(
    offset: table.offsets[index],
    kind: table.kinds[index],
    symbol: table.symbols[index],
    addend: table.addends[index],
    source: source,
  )
}

## Builds columnar relocation storage from contract records.
export pure columns_of_relocations(entries: List[object.Relocation]) -> Relocations {
  var offsets: List[Int] = []
  var kinds: List[Int] = []
  var symbols: List[Int] = []
  var addends: List[Int] = []
  var sources: List[Int] = []
  var source_offsets: List[Int] = []
  var source_kinds: List[Int] = []
  var source_symbols: List[Int] = []
  var source_addends: List[Int] = []
  for entry in entries {
    offsets += [entry.offset]
    kinds += [entry.kind]
    symbols += [entry.symbol]
    addends += [entry.addend]
    let source = entry.source
    if source != null {
      sources += [source_offsets.len()]
      source_offsets += [source.offset]
      source_kinds += [source.kind]
      source_symbols += [source.symbol]
      source_addends += [source.addend]
    } else {
      sources += [-1]
    }
  }
  Relocations(
    offsets: offsets,
    kinds: kinds,
    symbols: symbols,
    addends: addends,
    sources: sources,
    source_offsets: source_offsets,
    source_kinds: source_kinds,
    source_symbols: source_symbols,
    source_addends: source_addends,
  )
}

## Materializes the table back into contract records.
export pure relocations_of(table: Relocations) -> List[object.Relocation] {
  var entries: List[object.Relocation] = []
  for index in range(relocation_count(table)) {
    entries += [relocation_at(table, index)]
  }
  entries
}
