##! Experimental columnar symbol and relocation tables over dense scalar lists.
##! A table keeps one dense scalar column per numeric field and side lists for text; `symbol_at` and
##! `relocation_at` materialize the contract records, and the field accessors read a column without one.
##! Columns that hold only their default (a place payload, a suffix, a source relocation) are null and
##! absent instead of a list of defaults.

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
## `sections` holds the place's first numeric payload (-1 when unused); `subsections`, `labels`,
## `suffixes` and `discarded` are null when every symbol leaves them at their default.
export type Symbols = {
  names: List[Str],
  values: List[Int],
  sizes: List[Int],
  flags: List[Int],
  sections: List[Int],
  subsections: List[Int]? = null,
  labels: List[Str]? = null,
  suffixes: List[Str]? = null,
  discarded: List[Int]? = null,
}

## Relocations in columnar form. `sources` holds -1 for no source relocation, otherwise the index into
## the four `source_*` columns; it is null when no relocation has a source, and the `source_*` columns
## are empty then.
export type Relocations = {
  offsets: List[Int],
  kinds: List[Int],
  symbols: List[Int],
  addends: List[Int],
  sources: List[Int]? = null,
  source_offsets: List[Int] = [],
  source_kinds: List[Int] = [],
  source_symbols: List[Int] = [],
  source_addends: List[Int] = [],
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
  let tag = table.flags[index] / 2048
  let subsection = if tag == PLACE_IN_OBJECT { (table.subsections ?? [])[index] } else { -1 }
  let label = if (tag >= PLACE_CHUNK_START and tag <= PLACE_ORDER_SYMBOL) or tag == PLACE_PHYS_CHUNK_START or tag == PLACE_PHYS_CHUNK_END {
    (table.labels ?? [])[index]
  } else {
    ""
  }
  place_of(tag, table.sections[index], subsection, label)
}

## The object whose prevailing COMDAT group replaced this symbol's section, or null.
export pure symbol_discarded_from(table: Symbols, index: Int) -> Int? {
  let column = table.discarded
  if column == null { return null }
  let owner = column[index]
  if owner < 0 { null } else { owner }
}

## The symbol's `.symver` suffix; empty when none.
export pure symbol_suffix(table: Symbols, index: Int) -> Str {
  let column = table.suffixes
  if column == null { return "" }
  column[index]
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
    suffix: symbol_suffix(table, index),
    variant_pcs: symbol_variant_pcs(table, index),
    discarded_from: symbol_discarded_from(table, index),
  )
}

pure needs_subsection(entry: object.Symbol) -> Bool {
  entry.place is object.InObject(_, _)
}

pure needs_label(entry: object.Symbol) -> Bool {
  let parts = place_parts(entry.place)
  parts.label != ""
}

pure needs_suffix(entry: object.Symbol) -> Bool {
  entry.suffix != ""
}

pure needs_discarded(entry: object.Symbol) -> Bool {
  entry.discarded_from != null
}

## Builds columnar symbol storage from contract records; sparse columns are built only when populated.
export pure columns_of_symbols(entries: List[object.Symbol]) -> Symbols {
  let names = [entry.name for entry in entries]
  let values = [entry.value for entry in entries]
  let sizes = [entry.size for entry in entries]
  let flags = [
    packed(entry.bind, entry.kind, entry.visibility, entry.variant_pcs, place_parts(entry.place).tag)
    for entry in entries
  ]
  let sections = [place_parts(entry.place).section for entry in entries]
  let subsections = if [entry for entry in entries if needs_subsection(entry)].len() > 0 {
    [place_parts(entry.place).subsection for entry in entries]
  } else {
    null
  }
  let labels = if [entry for entry in entries if needs_label(entry)].len() > 0 {
    [place_parts(entry.place).label for entry in entries]
  } else {
    null
  }
  let suffixes = if [entry for entry in entries if needs_suffix(entry)].len() > 0 {
    [entry.suffix for entry in entries]
  } else {
    null
  }
  let discarded = if [entry for entry in entries if needs_discarded(entry)].len() > 0 {
    [entry.discarded_from ?? -1 for entry in entries]
  } else {
    null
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
  [symbol_at(table, index) for index in range(symbol_count(table))]
}

## The number of relocations in the table.
export pure relocation_count(table: Relocations) -> Int { table.offsets.len() }

## The relocation at index, materialized as the contract record.
export pure relocation_at(table: Relocations, index: Int) -> object.Relocation {
  var source: object.SourceRelocation? = null
  let source_column = table.sources
  if source_column != null {
    let source_index = source_column[index]
    if source_index >= 0 {
      source = object.SourceRelocation(
        offset: table.source_offsets[source_index],
        kind: table.source_kinds[source_index],
        symbol: table.source_symbols[source_index],
        addend: table.source_addends[source_index],
      )
    }
  }
  object.Relocation(
    offset: table.offsets[index],
    kind: table.kinds[index],
    symbol: table.symbols[index],
    addend: table.addends[index],
    source: source,
  )
}

pure has_source(entry: object.Relocation) -> Bool {
  entry.source != null
}

## Builds columnar relocation storage from contract records; the source columns are built only when populated.
export pure columns_of_relocations(entries: List[object.Relocation]) -> Relocations {
  let offsets = [entry.offset for entry in entries]
  let kinds = [entry.kind for entry in entries]
  let symbols = [entry.symbol for entry in entries]
  let addends = [entry.addend for entry in entries]
  if [entry for entry in entries if has_source(entry)].len() == 0 {
    return Relocations(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends)
  }
  var sources: List[Int] = []
  var source_offsets: List[Int] = []
  var source_kinds: List[Int] = []
  var source_symbols: List[Int] = []
  var source_addends: List[Int] = []
  for entry in entries {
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
  [relocation_at(table, index) for index in range(relocation_count(table))]
}

## Concatenates two columnar relocation tables, rebasing the right side's source indices.
export pure concat_relocations(left: Relocations, right: Relocations) -> Relocations {
  var offsets = left.offsets
  offsets += right.offsets
  var kinds = left.kinds
  kinds += right.kinds
  var symbols = left.symbols
  symbols += right.symbols
  var addends = left.addends
  addends += right.addends
  if left.sources == null and right.sources == null {
    return Relocations(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends)
  }
  let left_sources = left.sources ?? [0 for _ in range(left.offsets.len())]
  let right_sources = right.sources ?? [0 for _ in range(right.offsets.len())]
  let base = left.source_offsets.len()
  var sources: List[Int] = []
  for index in range(left_sources.len()) {
    let source = left_sources[index]
    sources += [if source < 0 { -1 } else { source }]
  }
  for index in range(right_sources.len()) {
    let source = right_sources[index]
    sources += [if source < 0 { -1 } else { base + source }]
  }
  var source_offsets = left.source_offsets
  source_offsets += right.source_offsets
  var source_kinds = left.source_kinds
  source_kinds += right.source_kinds
  var source_symbols = left.source_symbols
  source_symbols += right.source_symbols
  var source_addends = left.source_addends
  source_addends += right.source_addends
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
