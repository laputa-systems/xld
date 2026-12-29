##! A validated relocatable object. Every index and range in it has been checked by the reader.

use src.contracts.abi
use src.contracts.request

## Where a symbol is defined. InObject(object, section) is a section of another object, for contents a pass has moved.
## ChunkStart and ChunkEnd bound the named output section, ChunkSize is its size; only the linker's own object uses them, as it does the image edges:
## ImageStart is the address of the file header, ImageEnd the end of the last loaded section, TextEnd the end of the last
## executable one, DataEnd the end of the last loaded section with contents, BssStart the start of the zero-filled data.
export enum Place { Undefined, Absolute, Common, InSection(Int), InObject(Int, Int), ChunkStart(Str), ChunkEnd(Str), ChunkSize(Str), ImageStart, ImageEnd, TextEnd, DataEnd, BssStart, OrderSymbol(Str), PhysChunkStart(Str), PhysChunkEnd(Str), TlsBlockStart }

## One section header with its contents. NOBITS sections have empty data and a nonzero size.
## A pass discards a section by setting kind to SHT_NULL, size to 0 and data to b"", and emptying its relocations.
export type Section = {name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, size: Int, link: Int, info: Int, data: Bytes}

## A section a pass discarded: SHT_NULL with no size or contents, shared so each discarded section costs one slot.
export pure discarded_section() -> Section {
  Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

## One symbol. For Common, value is the required alignment. Hidden names of section symbols are empty.
## `suffix` holds a `.symver` `@@V` suffix, with `name` the base name; it is empty for every other symbol.
## `variant_pcs` is the AArch64 STO_AARCH64_VARIANT_PCS bit of st_other.
## discarded_from names the object whose prevailing COMDAT group replaced this symbol's section.
export type Symbol = {name: Str, value: Int, size: Int, bind: Int, kind: Int, visibility: Int, place: Place, suffix: Str = "", variant_pcs: Bool = false, discarded_from: Int? = null}

## The input relocation a relaxation replaced, kept for --emit-relocs.
export type SourceRelocation = {offset: Int, kind: Int, symbol: Int, addend: Int}

## One RELA entry. symbol indexes the object's own symbol table. source is the entry before a relaxation rewrote its
## instruction sequence, when --emit-relocs keeps that sequence described by the original relocation.
export type Relocation = {offset: Int, kind: Int, symbol: Int, addend: Int, source: SourceRelocation? = null}

## One section group. signature is the name of the symbol its section names. members index the object's sections.
export type Group = {signature: Str, comdat: Bool, members: List[Int]}

## The place tag of an undefined symbol.
export const PLACE_UNDEFINED = 0
## The place tag of an absolute symbol.
export const PLACE_ABSOLUTE = 1
## The place tag of a common symbol.
export const PLACE_COMMON = 2
## The place tag of a symbol in a section of its own object.
export const PLACE_IN_SECTION = 3
## The place tag of a symbol in a section of another object.
export const PLACE_IN_OBJECT = 4
## The place tag of a symbol at the start of a named output chunk.
export const PLACE_CHUNK_START = 5
## The place tag of a symbol at the end of a named output chunk.
export const PLACE_CHUNK_END = 6
## The place tag of a symbol whose value is a named output chunk's size.
export const PLACE_CHUNK_SIZE = 7
## The place tag of a symbol at the image start.
export const PLACE_IMAGE_START = 8
## The place tag of a symbol at the image end.
export const PLACE_IMAGE_END = 9
## The place tag of a symbol at the executable edge.
export const PLACE_TEXT_END = 10
## The place tag of a symbol at the data edge.
export const PLACE_DATA_END = 11
## The place tag of a symbol at the start of the zero-filled data.
export const PLACE_BSS_START = 12
## The place tag of a symbol whose value is an order symbol.
export const PLACE_ORDER_SYMBOL = 13
## The place tag of a symbol at a chunk's physical start.
export const PLACE_PHYS_CHUNK_START = 14
## The place tag of a symbol at a chunk's physical end.
export const PLACE_PHYS_CHUNK_END = 15
## The place tag of a symbol at the thread-local block start.
export const PLACE_TLS_BLOCK_START = 16

## Symbols in columnar form. `flags` packs the binding in its low 4 bits, the kind in the next 4, the visibility in
## the next 2, `variant_pcs` in bit 10 and the place tag from bit 11: `bind + kind * 16 + visibility * 256 +
## (if variant_pcs { 1024 } else { 0 }) + tag * 2048`. `sections` holds the place's first numeric payload (-1 when
## unused); `subsections`, `labels`, `suffixes` and `discarded` are null when every symbol leaves them at their default.
export type SymbolColumns = {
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
export type RelocationColumns = {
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

## One symbol at index, materialized as the contract record.
export type SymbolEdit = {index: Int, entry: Symbol}

## One relocation at index, materialized as the contract record.
export type RelocationEdit = {index: Int, entry: Relocation}

pure packed(bind: Int, kind: Int, visibility: Int, variant: Bool, tag: Int) -> Int {
  bind + kind * 16 + visibility * 256 + (if variant { 1 } else { 0 }) * 1024 + tag * 2048
}

type Parts = {tag: Int, section: Int, subsection: Int, label: Str}

pure place_parts(place: Place) -> Parts {
  match place {
    Undefined => Parts(tag: PLACE_UNDEFINED, section: -1, subsection: -1, label: "")
    Absolute => Parts(tag: PLACE_ABSOLUTE, section: -1, subsection: -1, label: "")
    Common => Parts(tag: PLACE_COMMON, section: -1, subsection: -1, label: "")
    InSection(section) => Parts(tag: PLACE_IN_SECTION, section: section, subsection: -1, label: "")
    InObject(at, section) => Parts(tag: PLACE_IN_OBJECT, section: at, subsection: section, label: "")
    ChunkStart(label) => Parts(tag: PLACE_CHUNK_START, section: -1, subsection: -1, label: label)
    ChunkEnd(label) => Parts(tag: PLACE_CHUNK_END, section: -1, subsection: -1, label: label)
    ChunkSize(label) => Parts(tag: PLACE_CHUNK_SIZE, section: -1, subsection: -1, label: label)
    ImageStart => Parts(tag: PLACE_IMAGE_START, section: -1, subsection: -1, label: "")
    ImageEnd => Parts(tag: PLACE_IMAGE_END, section: -1, subsection: -1, label: "")
    TextEnd => Parts(tag: PLACE_TEXT_END, section: -1, subsection: -1, label: "")
    DataEnd => Parts(tag: PLACE_DATA_END, section: -1, subsection: -1, label: "")
    BssStart => Parts(tag: PLACE_BSS_START, section: -1, subsection: -1, label: "")
    OrderSymbol(label) => Parts(tag: PLACE_ORDER_SYMBOL, section: -1, subsection: -1, label: label)
    PhysChunkStart(label) => Parts(tag: PLACE_PHYS_CHUNK_START, section: -1, subsection: -1, label: label)
    PhysChunkEnd(label) => Parts(tag: PLACE_PHYS_CHUNK_END, section: -1, subsection: -1, label: label)
    TlsBlockStart => Parts(tag: PLACE_TLS_BLOCK_START, section: -1, subsection: -1, label: "")
  }
}

pure place_of(tag: Int, section: Int, subsection: Int, label: Str) -> Place {
  if tag == PLACE_ABSOLUTE { return Absolute }
  if tag == PLACE_COMMON { return Common }
  if tag == PLACE_IN_SECTION { return InSection(section) }
  if tag == PLACE_IN_OBJECT { return InObject(section, subsection) }
  if tag == PLACE_CHUNK_START { return ChunkStart(label) }
  if tag == PLACE_CHUNK_END { return ChunkEnd(label) }
  if tag == PLACE_CHUNK_SIZE { return ChunkSize(label) }
  if tag == PLACE_IMAGE_START { return ImageStart }
  if tag == PLACE_IMAGE_END { return ImageEnd }
  if tag == PLACE_TEXT_END { return TextEnd }
  if tag == PLACE_DATA_END { return DataEnd }
  if tag == PLACE_BSS_START { return BssStart }
  if tag == PLACE_ORDER_SYMBOL { return OrderSymbol(label) }
  if tag == PLACE_PHYS_CHUNK_START { return PhysChunkStart(label) }
  if tag == PLACE_PHYS_CHUNK_END { return PhysChunkEnd(label) }
  if tag == PLACE_TLS_BLOCK_START { return TlsBlockStart }
  Undefined
}

## The place tag of the symbol at index.
export pure symbol_place_tag(table: SymbolColumns, index: Int) -> Int { table.flags[index] / 2048 }

## Whether the symbol is undefined.
export pure symbol_undefined(table: SymbolColumns, index: Int) -> Bool { table.flags[index] / 2048 == PLACE_UNDEFINED }

## Whether the symbol is a common symbol.
export pure symbol_common(table: SymbolColumns, index: Int) -> Bool { table.flags[index] / 2048 == PLACE_COMMON }

## Whether the symbol has an absolute value.
export pure symbol_absolute(table: SymbolColumns, index: Int) -> Bool { table.flags[index] / 2048 == PLACE_ABSOLUTE }

## The section index of a symbol placed in a section of its own object, or null.
export pure symbol_in_section(table: SymbolColumns, index: Int) -> Int? {
  let flags = table.flags[index]
  if flags / 2048 != PLACE_IN_SECTION { return null }
  table.sections[index]
}

## Whether two symbols have the same place, comparing the place columns without materializing them.
export pure symbol_same_place(left: SymbolColumns, left_index: Int, right: SymbolColumns, right_index: Int) -> Bool {
  let left_tag = left.flags[left_index] / 2048
  let right_tag = right.flags[right_index] / 2048
  if left_tag != right_tag { return false }
  if left.sections[left_index] != right.sections[right_index] { return false }
  if left_tag == PLACE_IN_OBJECT {
    let left_subsections = left.subsections
    let right_subsections = right.subsections
    let a = if left_subsections != null { left_subsections[left_index] } else { -1 }
    let b = if right_subsections != null { right_subsections[right_index] } else { -1 }
    if a != b { return false }
  }
  if (left_tag >= PLACE_CHUNK_START and left_tag <= PLACE_ORDER_SYMBOL) or left_tag == PLACE_PHYS_CHUNK_START or left_tag == PLACE_PHYS_CHUNK_END {
    let left_labels = left.labels
    let right_labels = right.labels
    let a = if left_labels != null { left_labels[left_index] } else { "" }
    let b = if right_labels != null { right_labels[right_index] } else { "" }
    if a != b { return false }
  }
  true
}

## The number of symbols in the table.
export pure symbol_count(table: SymbolColumns) -> Int { table.values.len() }

## The symbol's name.
export pure symbol_name(table: SymbolColumns, index: Int) -> Str { table.names[index] }

## The symbol's value, or alignment for a common symbol.
export pure symbol_value(table: SymbolColumns, index: Int) -> Int { table.values[index] }

## The symbol's size.
export pure symbol_size(table: SymbolColumns, index: Int) -> Int { table.sizes[index] }

## The symbol's bind code, `st_info / 16`.
export pure symbol_bind(table: SymbolColumns, index: Int) -> Int { table.flags[index] % 16 }

## The symbol's kind code, `st_info % 16`.
export pure symbol_kind(table: SymbolColumns, index: Int) -> Int { (table.flags[index] / 16) % 16 }

## The symbol's visibility, `st_other % 4`.
export pure symbol_visibility(table: SymbolColumns, index: Int) -> Int { (table.flags[index] / 256) % 4 }

## Whether the symbol carries the AArch64 STO_AARCH64_VARIANT_PCS bit.
export pure symbol_variant_pcs(table: SymbolColumns, index: Int) -> Bool { (table.flags[index] / 1024) % 2 == 1 }

## The symbol's place, materialized from the place columns.
export pure symbol_place(table: SymbolColumns, index: Int) -> Place {
  let tag = symbol_place_tag(table, index)
  let subsection_column = table.subsections
  let subsection = if tag == PLACE_IN_OBJECT and subsection_column != null { subsection_column[index] } else { -1 }
  let label_column = table.labels
  let labelled = (tag >= PLACE_CHUNK_START and tag <= PLACE_ORDER_SYMBOL) or tag == PLACE_PHYS_CHUNK_START or tag == PLACE_PHYS_CHUNK_END
  let label = if labelled and label_column != null { label_column[index] } else { "" }
  place_of(tag, table.sections[index], subsection, label)
}

## The object whose prevailing COMDAT group replaced this symbol's section, or null.
export pure symbol_discarded_from(table: SymbolColumns, index: Int) -> Int? {
  let column = table.discarded
  if column == null { return null }
  let owner = column[index]
  if owner < 0 { null } else { owner }
}

## The symbol's `.symver` suffix; empty when none.
export pure symbol_suffix(table: SymbolColumns, index: Int) -> Str {
  let column = table.suffixes
  if column == null { return "" }
  column[index]
}

## The symbol at index, materialized as the contract record.
export pure symbol_at(table: SymbolColumns, index: Int) -> Symbol {
  Symbol(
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

## Builds columnar symbol storage from contract records; sparse columns are built only when populated.
export pure columns_of_symbols(entries: List[Symbol]) -> SymbolColumns {
  var names: List[Str] = []
  var values: List[Int] = []
  var sizes: List[Int] = []
  var flags: List[Int] = []
  var sections: List[Int] = []
  var subsections: List[Int] = []
  var labels: List[Str] = []
  var any_subsection = false
  var any_label = false
  var any_suffix = false
  var any_discarded = false
  for entry in entries {
    let parts = place_parts(entry.place)
    names += [entry.name]
    values += [entry.value]
    sizes += [entry.size]
    flags += [packed(entry.bind, entry.kind, entry.visibility, entry.variant_pcs, parts.tag)]
    sections += [parts.section]
    subsections += [parts.subsection]
    labels += [parts.label]
    if parts.tag == PLACE_IN_OBJECT { any_subsection = true }
    if parts.label != "" { any_label = true }
    if entry.suffix != "" { any_suffix = true }
    if entry.discarded_from != null { any_discarded = true }
  }
  var subsection_column: List[Int]? = null
  if any_subsection { subsection_column = subsections }
  var label_column: List[Str]? = null
  if any_label { label_column = labels }
  var suffix_column: List[Str]? = null
  if any_suffix { suffix_column = [entry.suffix for entry in entries] }
  var discarded_column: List[Int]? = null
  if any_discarded { discarded_column = [entry.discarded_from ?? -1 for entry in entries] }
  SymbolColumns(
    names: names,
    values: values,
    sizes: sizes,
    flags: flags,
    sections: sections,
    subsections: subsection_column,
    labels: label_column,
    suffixes: suffix_column,
    discarded: discarded_column,
  )
}

## Materializes the table back into contract records.
export pure symbols_of(table: SymbolColumns) -> List[Symbol] {
  [symbol_at(table, index) for index in range(symbol_count(table))]
}

pure trim_ints(column: List[Int]) -> List[Int]? {
  for value in column {
    if value != -1 { return column }
  }
  null
}

pure trim_texts(column: List[Str]) -> List[Str]? {
  for value in column {
    if value != "" { return column }
  }
  null
}

## The symbols from index start up to stop, as their own columnar table.
export pure slice_symbols(table: SymbolColumns, start: Int, stop: Int) -> SymbolColumns {
  let count = symbol_count(table)
  let low = if start < 0 { 0 } else if start > count { count } else { start }
  let high = if stop < low { low } else if stop > count { count } else { stop }
  let subsections = table.subsections
  let labels = table.labels
  let suffixes = table.suffixes
  let discarded = table.discarded
  SymbolColumns(
    names: table.names[low..high],
    values: table.values[low..high],
    sizes: table.sizes[low..high],
    flags: table.flags[low..high],
    sections: table.sections[low..high],
    subsections: if subsections == null { null } else { trim_ints(subsections[low..high]) },
    labels: if labels == null { null } else { trim_texts(labels[low..high]) },
    suffixes: if suffixes == null { null } else { trim_texts(suffixes[low..high]) },
    discarded: if discarded == null { null } else { trim_ints(discarded[low..high]) },
  )
}

## Concatenates two columnar symbol tables; the right side's sparse columns fill from defaults.
export pure concat_symbols(left: SymbolColumns, right: SymbolColumns) -> SymbolColumns {
  let left_count = symbol_count(left)
  let right_count = symbol_count(right)
  let subsections = if left.subsections == null and right.subsections == null {
    null
  } else {
    (left.subsections ?? [-1 for _ in range(left_count)]) + (right.subsections ?? [-1 for _ in range(right_count)])
  }
  let labels = if left.labels == null and right.labels == null {
    null
  } else {
    (left.labels ?? ["" for _ in range(left_count)]) + (right.labels ?? ["" for _ in range(right_count)])
  }
  let suffixes = if left.suffixes == null and right.suffixes == null {
    null
  } else {
    (left.suffixes ?? ["" for _ in range(left_count)]) + (right.suffixes ?? ["" for _ in range(right_count)])
  }
  let discarded = if left.discarded == null and right.discarded == null {
    null
  } else {
    (left.discarded ?? [-1 for _ in range(left_count)]) + (right.discarded ?? [-1 for _ in range(right_count)])
  }
  SymbolColumns(
    names: left.names + right.names,
    values: left.values + right.values,
    sizes: left.sizes + right.sizes,
    flags: left.flags + right.flags,
    sections: left.sections + right.sections,
    subsections: subsections,
    labels: labels,
    suffixes: suffixes,
    discarded: discarded,
  )
}

pure sparse_subsections(table: SymbolColumns, edits: List[SymbolEdit]) -> List[Int]? {
  let count = symbol_count(table)
  let needed = table.subsections != null or [edit for edit in edits if edit.entry.place is InObject(_, _)].len() > 0
  if !needed { return null }
  var column = table.subsections ?? [-1 for _ in range(count)]
  for edit in edits { column[edit.index] = place_parts(edit.entry.place).subsection }
  trim_ints(column)
}

pure sparse_labels(table: SymbolColumns, edits: List[SymbolEdit]) -> List[Str]? {
  let count = symbol_count(table)
  let needed = table.labels != null or [edit for edit in edits if place_parts(edit.entry.place).label != ""].len() > 0
  if !needed { return null }
  var column = table.labels ?? ["" for _ in range(count)]
  for edit in edits { column[edit.index] = place_parts(edit.entry.place).label }
  trim_texts(column)
}

pure sparse_suffixes(table: SymbolColumns, edits: List[SymbolEdit]) -> List[Str]? {
  let count = symbol_count(table)
  let needed = table.suffixes != null or [edit for edit in edits if edit.entry.suffix != ""].len() > 0
  if !needed { return null }
  var column = table.suffixes ?? ["" for _ in range(count)]
  for edit in edits { column[edit.index] = edit.entry.suffix }
  trim_texts(column)
}

pure sparse_discarded(table: SymbolColumns, edits: List[SymbolEdit]) -> List[Int]? {
  let count = symbol_count(table)
  let needed = table.discarded != null or [edit for edit in edits if edit.entry.discarded_from != null].len() > 0
  if !needed { return null }
  var column = table.discarded ?? [-1 for _ in range(count)]
  for edit in edits { column[edit.index] = edit.entry.discarded_from ?? -1 }
  trim_ints(column)
}

## The table with the edited symbols replaced, built from the columns the edits change.
export pure update_symbols(table: SymbolColumns, edits: List[SymbolEdit]) -> SymbolColumns {
  if edits.is_empty() { return table }
  var names = table.names
  var values = table.values
  var sizes = table.sizes
  var flags = table.flags
  var sections = table.sections
  for edit in edits {
    let index = edit.index
    let entry = edit.entry
    let parts = place_parts(entry.place)
    names[index] = entry.name
    values[index] = entry.value
    sizes[index] = entry.size
    flags[index] = packed(entry.bind, entry.kind, entry.visibility, entry.variant_pcs, parts.tag)
    sections[index] = parts.section
  }
  SymbolColumns(
    names: names,
    values: values,
    sizes: sizes,
    flags: flags,
    sections: sections,
    subsections: sparse_subsections(table, edits),
    labels: sparse_labels(table, edits),
    suffixes: sparse_suffixes(table, edits),
    discarded: sparse_discarded(table, edits),
  )
}

## The number of relocations in an empty relocation table.
export pure empty_relocations() -> RelocationColumns {
  RelocationColumns(offsets: [], kinds: [], symbols: [], addends: [])
}

## The number of relocations in the table.
export pure relocation_count(table: RelocationColumns) -> Int { table.offsets.len() }

## The relocation's field offset.
export pure relocation_offset(table: RelocationColumns, index: Int) -> Int { table.offsets[index] }

## The relocation's type.
export pure relocation_kind(table: RelocationColumns, index: Int) -> Int { table.kinds[index] }

## The relocation's symbol index.
export pure relocation_symbol(table: RelocationColumns, index: Int) -> Int { table.symbols[index] }

## The relocation's addend.
export pure relocation_addend(table: RelocationColumns, index: Int) -> Int { table.addends[index] }

## Whether the relocation replaced a relaxation and keeps its source.
export pure relocation_has_source(table: RelocationColumns, index: Int) -> Bool {
  let column = table.sources
  if column == null { return false }
  column[index] >= 0
}

## The relocation's source, materialized from the source columns, or null.
export pure relocation_source(table: RelocationColumns, index: Int) -> SourceRelocation? {
  let source_column = table.sources
  if source_column == null { return null }
  let source_index = source_column[index]
  if source_index < 0 { return null }
  SourceRelocation(
    offset: table.source_offsets[source_index],
    kind: table.source_kinds[source_index],
    symbol: table.source_symbols[source_index],
    addend: table.source_addends[source_index],
  )
}

## The relocation at index, materialized as the contract record.
export pure relocation_at(table: RelocationColumns, index: Int) -> Relocation {
  Relocation(
    offset: table.offsets[index],
    kind: table.kinds[index],
    symbol: table.symbols[index],
    addend: table.addends[index],
    source: relocation_source(table, index),
  )
}

pure has_source(entry: Relocation) -> Bool {
  entry.source != null
}

## Builds columnar relocation storage from contract records; the source columns are built only when populated.
export pure columns_of_relocations(entries: List[Relocation]) -> RelocationColumns {
  let offsets = [entry.offset for entry in entries]
  let kinds = [entry.kind for entry in entries]
  let symbols = [entry.symbol for entry in entries]
  let addends = [entry.addend for entry in entries]
  if [entry for entry in entries if has_source(entry)].len() == 0 {
    return RelocationColumns(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends)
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
  RelocationColumns(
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

## Converts one relocation record list per section into columnar tables.
export pure columns_of_relocation_sections(tables: List[List[Relocation]]) -> List[RelocationColumns] {
  [columns_of_relocations(entries) for entries in tables]
}

## Materializes the table back into contract records.
export pure relocations_of(table: RelocationColumns) -> List[Relocation] {
  [relocation_at(table, index) for index in range(relocation_count(table))]
}

## Concatenates two columnar relocation tables, rebasing the right side's source indices.
export pure concat_relocations(left: RelocationColumns, right: RelocationColumns) -> RelocationColumns {
  var offsets = left.offsets
  offsets += right.offsets
  var kinds = left.kinds
  kinds += right.kinds
  var symbols = left.symbols
  symbols += right.symbols
  var addends = left.addends
  addends += right.addends
  if left.sources == null and right.sources == null {
    return RelocationColumns(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends)
  }
  var sources: List[Int] = []
  let left_source_column = left.sources
  if left_source_column != null {
    for value in left_source_column {
      sources += [if value < 0 { -1 } else { value }]
    }
  } else {
    for _ in range(left.offsets.len()) { sources += [-1] }
  }
  let base = left.source_offsets.len()
  let right_source_column = right.sources
  if right_source_column != null {
    for value in right_source_column {
      sources += [if value < 0 { -1 } else { base + value }]
    }
  } else {
    for _ in range(right.offsets.len()) { sources += [-1] }
  }
  var source_offsets = left.source_offsets
  source_offsets += right.source_offsets
  var source_kinds = left.source_kinds
  source_kinds += right.source_kinds
  var source_symbols = left.source_symbols
  source_symbols += right.source_symbols
  var source_addends = left.source_addends
  source_addends += right.source_addends
  RelocationColumns(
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

## The table with the edited relocations replaced, built from the columns the edits change.
export pure update_relocations(table: RelocationColumns, edits: List[RelocationEdit]) -> RelocationColumns {
  if edits.is_empty() { return table }
  var offsets = table.offsets
  var kinds = table.kinds
  var symbols = table.symbols
  var addends = table.addends
  var source_offsets = table.source_offsets
  var source_kinds = table.source_kinds
  var source_symbols = table.source_symbols
  var source_addends = table.source_addends
  let count = table.offsets.len()
  let needed = table.sources != null or [edit for edit in edits if has_source(edit.entry)].len() > 0
  var source_column: List[Int] = if needed { table.sources ?? [-1 for _ in range(count)] } else { [] }
  for edit in edits {
    let index = edit.index
    let entry = edit.entry
    offsets[index] = entry.offset
    kinds[index] = entry.kind
    symbols[index] = entry.symbol
    addends[index] = entry.addend
    if needed {
      let source = entry.source
      if source != null {
        let at = source_offsets.len()
        source_offsets += [source.offset]
        source_kinds += [source.kind]
        source_symbols += [source.symbol]
        source_addends += [source.addend]
        source_column[index] = at
      } else {
        source_column[index] = -1
      }
    }
  }
  let sources = if needed { trim_ints(source_column) } else { null }
  if sources == null {
    return RelocationColumns(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends)
  }
  RelocationColumns(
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

## One relocatable object. relocations[i] applies to sections[i]. Symbols below first_global are local.
## is_rust marks an object whose .comment says rustc made it, which decides how legacy names demangle.
export type Object = {
  name: Str,
  machine: request.Machine,
  sections: List[Section],
  symbols: SymbolColumns,
  first_global: Int,
  relocations: List[RelocationColumns],
  groups: List[Group] = [],
  is_rust: Bool = false,
}
