##! The output symbol table. Order: the null symbol, one section symbol per output section and table, each object's local
##! symbols in input order, then the global symbols.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.elf.names as elfn
use src.emit.pack
use src.emit.sections
use src.emit.strtab
use src.layout.arrange
use src.layout.tls as thread
use src.version.names as symnames

const VISIBILITY_INTERNAL = 1
const VISIBILITY_HIDDEN = 2

## What the symbol table keeps: --discard-all, --discard-locals, --retain-symbols-file, and whether the image has a
## section header table, which decides both section symbols and the .shstrtab symbol.
export type Rules = {
  discard_all: Bool = false,
  discard_locals: Bool = true,
  retained: List[Str]? = null,
  headers: Bool = true,
  marked: Map[Bool]? = null,
  import_names: Map[Str] = {},
}

type Entry = {name: Str, info: Int, shndx: Int, value: Int, size: Int, section: Bool = true, other: Int = 0}

type Placement = {shndx: Int, value: Int, section: Bool = true}

# The first or last output section called name, for the symbols that mark its edges.
pure tls_section(layout: plan.Layout) -> Int {
  for position, chunk in layout.chunks {
    if chunk.flags.word_and(abi.SHF_TLS) != 0 { return position + 1 }
  }
  abi.SHN_ABS
}

pure edge_index(layout: plan.Layout, name: Str, last: Bool) -> Int {
  var found = 0
  for position, chunk in layout.chunks {
    if chunk.name != name { continue }
    found = position + 1
    if !last { break }
  }
  found
}

# The section an image edge belongs to: the last one that contains or ends at the address. The file header is in none.
pure edge_of_image(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Result[Placement?, failure.LinkError] {
  let address = arrange.symbol_address(resolution, layout, site)?
  var found = abi.SHN_ABS
  for position, chunk in layout.chunks {
    if chunk.address != 0 and address >= chunk.address and address <= chunk.address + chunk.size { found = position + 1 }
  }
  Ok(Placement(shndx: found, value: address, section: found != abi.SHN_ABS))
}

pure placed_in_file(layout: plan.Layout, owner: Int, section: Int) -> Int? {
  if owner >= layout.positions.len() { return null }
  let row = layout.positions[owner]
  if section >= row.len() { return null }
  row[section]
}

pure row_placement(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], owner: Int, address_row: List[Int?], position_row: List[Int?], shndx_row: List[Int], site: plan.Site, in_file: Bool, template: plan.Segment?) -> Result[Placement?, failure.LinkError] {
  let table = resolution.objects[site.object].symbols
  let tag = object.symbol_place_tag(table, site.symbol)
  if tag != object.PLACE_IN_SECTION { return placement(resolution, layout, shndx, site, in_file) }
  let section = table.sections[site.symbol]
  if site.object != owner { return placement(resolution, layout, shndx, site, in_file) }
  let loaded = address_row[section]
  let placed = if section < position_row.len() { position_row[section] } else { null }
  if loaded == null and placed == null { return Ok(null) }
  if loaded == null and !in_file { return placement(resolution, layout, shndx, site, in_file) }
  let base = if loaded != null { loaded ?? 0 } else { placed ?? 0 }
  let address = base + table.values[site.symbol]
  let kind = object.symbol_kind(table, site.symbol)
  let thread_local = kind == abi.STT_TLS
  let index = if section < shndx_row.len() { shndx_row[section] } else { 0 }
  Ok(Placement(shndx: index, value: if thread_local and template != null { address - thread.block_start(template ?? plan.Segment(kind: 0, flags: 0, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 1)) } else { address }))
}

pure in_section(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], site: plan.Site, owner: Int, section: Int, in_file: Bool, table: object.SymbolColumns, symbol_index: Int) -> Result[Placement?, failure.LinkError] {
  let loaded = layout.addresses[owner][section]
  let kind = object.symbol_kind(table, symbol_index)
  let value = table.values[symbol_index]
  if loaded != null and !in_file and kind != abi.STT_TLS {
    return Ok(Placement(shndx: shndx[owner][section], value: (loaded ?? 0) + value))
  }
  let placed = placed_in_file(layout, owner, section)
  if loaded == null and placed == null { return Ok(null) }
  let address = if loaded == null or in_file { arrange.symbol_in_file(resolution, layout, site)? } else { arrange.symbol_address(resolution, layout, site)? }
  if kind == abi.STT_TLS {
    # A thread-local symbol's value is its offset in the template, not an address.
    let template = thread.segment(layout)
    return Ok(Placement(shndx: shndx[owner][section], value: if template != null { address - thread.block_start(template) } else { address }))
  }
  Ok(Placement(shndx: shndx[owner][section], value: address))
}

# Where a defined symbol is in the output, or null when it has no place there: its section was discarded or never loaded.
pure placement(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], site: plan.Site, in_file: Bool) -> Result[Placement?, failure.LinkError] {
  let table = resolution.objects[site.object].symbols
  let value = table.values[site.symbol]
  let kind = object.symbol_kind(table, site.symbol)
  let tag = object.symbol_place_tag(table, site.symbol)
  if tag == object.PLACE_ABSOLUTE { return Ok(Placement(shndx: abi.SHN_ABS, value: value, section: false)) }
  if tag == object.PLACE_UNDEFINED { return Ok(Placement(shndx: abi.SHN_UNDEF, value: 0, section: false)) }
  if tag == object.PLACE_COMMON { return Ok(null) }
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[site.symbol]
    let loaded = layout.addresses[site.object][section]
    if loaded != null and !in_file and kind != abi.STT_TLS {
      return Ok(Placement(shndx: shndx[site.object][section], value: (loaded ?? 0) + value))
    }
    return in_section(resolution, layout, shndx, site, site.object, section, in_file, table, site.symbol)
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[site.symbol]
    let subsections = table.subsections
    let section = if subsections != null { subsections[site.symbol] } else { -1 }
    let loaded = layout.addresses[owner][section]
    if loaded != null and !in_file and kind != abi.STT_TLS {
      return Ok(Placement(shndx: shndx[owner][section], value: (loaded ?? 0) + value))
    }
    return in_section(resolution, layout, shndx, site, owner, section, in_file, table, site.symbol)
  }
  if tag == object.PLACE_CHUNK_START {
    let labels = table.labels
    let name = if labels != null { labels[site.symbol] } else { "" }
    let address = arrange.symbol_address(resolution, layout, site)?
    return Ok(Placement(shndx: edge_index(layout, name, false), value: address))
  }
  if tag == object.PLACE_CHUNK_END {
    let labels = table.labels
    let name = if labels != null { labels[site.symbol] } else { "" }
    let address = arrange.symbol_address(resolution, layout, site)?
    return Ok(Placement(shndx: edge_index(layout, name, true), value: address))
  }
  if tag == object.PLACE_TLS_BLOCK_START {
    let template = thread.segment(layout)
    if template == null { return Ok(Placement(shndx: abi.SHN_ABS, value: 0)) }
    let address = arrange.symbol_address(resolution, layout, site)?
    return Ok(Placement(shndx: tls_section(layout), value: address - thread.block_start(template)))
  }
  if tag > object.PLACE_TLS_BLOCK_START { return Ok(Placement(shndx: abi.SHN_UNDEF, value: 0, section: false)) }
  edge_of_image(resolution, layout, site)
}

pure entry_of(table: object.SymbolColumns, index: Int, bind: Int, at: Placement, other: Int = 0) -> Entry {
  let kind = object.symbol_kind(table, index)
  Entry(name: symnames.base(table.names[index]), info: bind * 16 + kind, shndx: at.shndx, value: at.value, size: if at.shndx == abi.SHN_UNDEF { 0 } else { table.sizes[index] }, section: at.section, other: other)
}

pure undefined_entry(table: object.SymbolColumns, index: Int, name: Str, bind: Int) -> Entry {
  let kind = object.symbol_kind(table, index)
  Entry(name: name, info: bind * 16 + kind, shndx: abi.SHN_UNDEF, value: 0, size: 0)
}

pure encoded_shndx(item: Entry) -> Int {
  if item.section and item.shndx >= abi.SHN_LORESERVE { abi.SHN_XINDEX } else { item.shndx }
}

pure encode(item: Entry, strings: strtab.Table) -> Result[Bytes, failure.LinkError] {
  let name_offset = strtab.offset(strings, item.name)
  let name_field = if name_offset >= 0 and name_offset <= 4294967295 { bytes.pack_le(name_offset, 4) ?? b"" } else { pack.field(name_offset, 4)? }
  Ok(bytes.concat([
    name_field, bytes.pack_le(item.info, 1) ?? b"", pack.field(item.other, 1)?, bytes.pack_le(encoded_shndx(item), 2) ?? b"",
    pack.word(item.value), pack.field(item.size, 8)?,
  ]))
}

type Collected = {locals: List[Entry], globals: List[Entry], local_position: List[List[Int]], global_position: List[List[Int]], undefined_position: Map[Int]}

## The output symbol table with the index each input symbol has in it, for --emit-relocs. Section header i has a section
## symbol at index i, followed by the locals and then the globals. undefined maps the name of a symbol nothing defines
## that is referenced by a relocation to its entry.
export type Emitted = {tables: sections.Tables, index: List[List[Int]], undefined: Map[Int]}

## The names of --retain-symbols-file: one per line, spaces and tabs trimmed, empty lines dropped.
export pure retained_names(data: Bytes) -> List[Str] {
  var names: List[Str] = []
  var start = 0
  while start <= data.len() {
    let end = data.find(b"\n", start: start) ?? data.len()
    var first = start
    var last = end
    while first < last and ((data.byte_at(first) ?? 0) == 32 or (data.byte_at(first) ?? 0) == 9) { first += 1 }
    while last > first and ((data.byte_at(last - 1) ?? 0) == 32 or (data.byte_at(last - 1) ?? 0) == 9) { last -= 1 }
    if last > first { names += [elfn.decode(data[first..last])] }
    if end == data.len() { break }
    start = end + 1
  }
  names
}

pure section_entry(index: Int, value: Int) -> Entry {
  Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, shndx: index, value: value, size: 0)
}

# A section symbol for every output section, then .symtab, .strtab and, when headers exist, .shstrtab. Without a header
# table the donor still numbers and lists .strtab and .symtab in that order.
pure section_symbols(layout: plan.Layout, headers: Bool) -> List[Entry] {
  var entries: List[Entry] = []
  for position, chunk in layout.chunks {
    entries += [section_entry(position + 1, chunk.address)]
  }
  let first = layout.chunks.len() + 1
  let count = if headers { 3 } else { 2 }
  for offset in range(count) {
    entries += [section_entry(first + offset, 0)]
  }
  entries
}

pure temporary(name: Str) -> Bool {
  if name.starts_with(".L") { return true }
  name.byte_len() == 3 and (name.byte_at(0) ?? 0) == 76 and (name.byte_at(1) ?? 0) == 48 and (name.byte_at(2) ?? 0) == 1
}

pure mergeable(resolution: plan.Resolution, unit: object.Object, table: object.SymbolColumns, index: Int) -> Bool {
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[index]
    return unit.sections[section].flags.word_and(abi.SHF_MERGE) != 0
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return resolution.objects[owner].sections[section].flags.word_and(abi.SHF_MERGE) != 0
  }
  false
}

const LINKER = "<linker>"

# The st_other byte of a defined symbol's entry: input symbols keep their visibility, as the donor copies it, while
# linker-synthesized symbols are written with default visibility.
pure symbol_other(resolution: plan.Resolution, owner: Int, table: object.SymbolColumns, index: Int) -> Int {
  if resolution.objects[owner].name == LINKER { return 0 }
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION { return object.symbol_visibility(table, index) }
  if tag == object.PLACE_IN_OBJECT { return object.symbol_visibility(table, index) }
  0
}

# Collects the local and global symbol entries of every object under the rules. Section and discarded-symbol locals are
# left out; a .L name is kept only when rules.discard_locals is false and it is in an ordinary section. An undefined
# symbol that nothing defines is written once with its binding and gets its index for --emit-relocs.
pure collect_entries(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool, rules: Rules, track: Bool) -> Result[Collected, failure.LinkError] {
  let shndx = sections.indices(resolution, layout)
  var kept: Map[Bool] = {}
  var filter = false
  if let names = rules.retained {
    filter = true
    for name in names { kept[name] = true }
  }
  var locals: List[Entry] = []
  for thunk in layout.thunks {
    locals += [Entry(name: thunk.name, info: abi.STB_LOCAL * 16 + abi.STT_FUNC, shndx: thunk.chunk + 1, value: thunk.address, size: 0)]
  }
  var globals: List[Entry] = []
  var undefined_seen: Map[Bool] = {}
  var local_position: List[List[Int]] = if track { [[-1 for _ in range(object.symbol_count(unit.symbols))] for unit in resolution.objects] } else { [] }
  var global_position: List[List[Int]] = if track { [[-1 for _ in range(object.symbol_count(unit.symbols))] for unit in resolution.objects] } else { [] }
  var undefined_position: Map[Int] = {}
  let address_rows = layout.addresses
  let position_rows = layout.positions
  let template = thread.segment(layout)
  for owner, unit in resolution.objects {
    let address_row = if owner < address_rows.len() { address_rows[owner] } else { [] }
    let position_row = if owner < position_rows.len() { position_rows[owner] } else { [] }
    let shndx_row = if owner < shndx.len() { shndx[owner] } else { [] }
    let table = unit.symbols
    let names = table.names
    for index in range(object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      let kind = object.symbol_kind(table, index)
      let undefined = tag == object.PLACE_UNDEFINED
      let name = names[index]
      if index < unit.first_global {
        if rules.discard_all or filter { continue }
        if kind == abi.STT_SECTION or undefined { continue }
        var removable = false
        if temporary(name) {
          if rules.discard_locals {
            removable = true
          } else {
            let merged = mergeable(resolution, unit, table, index)
            if merged { removable = true }
          }
        }
        if removable { continue }
        let at = row_placement(resolution, layout, shndx, owner, address_row, position_row, shndx_row, plan.Site(object: owner, symbol: index), in_file, template)?
        if at != null {
          if track { local_position[owner][index] = locals.len() }
          locals += [entry_of(table, index, abi.STB_LOCAL, at, symbol_other(resolution, owner, table, index))]
        }
        continue
      }
      if undefined {
        let key = symnames.symbol_key_at(table, index)
        if let live = rules.marked {
          if key not in live { continue }
        }
        if filter and name not in kept { continue }
        if key not in resolution.sites and key not in undefined_seen {
          undefined_seen[key] = true
          if track { undefined_position[key] = globals.len() }
          let shown = rules.import_names.get(key) ?? symnames.base(name)
          let bind_code = object.symbol_bind(table, index)
          globals += [undefined_entry(table, index, shown, bind_code)]
        }
        continue
      }
      let defining = resolution.sites.get(symnames.symbol_key_at(table, index))
      guard let site = defining else { continue }
      if site.object != owner or site.symbol != index { continue }
      if filter and name not in kept { continue }
      let at = row_placement(resolution, layout, shndx, owner, address_row, position_row, shndx_row, site, in_file, template)?
      if at == null { continue }
      if unit.name == "<linker>" and kind == abi.STT_FUNC {
        var in_plt = false
        if tag == object.PLACE_IN_SECTION {
          let local_section = table.sections[index]
          if local_section < unit.sections.len() {
            if unit.sections[local_section].name == ".plt" { in_plt = true }
          }
        }
        if in_plt {
          if track { global_position[owner][index] = globals.len() }
          let shown = rules.import_names.get(symnames.symbol_key_at(table, index)) ?? name
          let bind_code = object.symbol_bind(table, index)
          globals += [undefined_entry(table, index, shown, bind_code)]
          continue
        }
      }
      let visibility = object.symbol_visibility(table, index)
      let bind_code = object.symbol_bind(table, index)
      if visibility == VISIBILITY_HIDDEN or visibility == VISIBILITY_INTERNAL or name in resolution.localized {
        if track { local_position[owner][index] = locals.len() }
        locals += [entry_of(table, index, abi.STB_LOCAL, at, symbol_other(resolution, owner, table, index))]
      } else {
        if track { global_position[owner][index] = globals.len() }
        globals += [entry_of(table, index, bind_code, at, symbol_other(resolution, owner, table, index))]
      }
    }
  }
  Ok(Collected(locals: locals, globals: globals, local_position: local_position, global_position: global_position, undefined_position: undefined_position))
}

pure encode_table(entries: List[Entry], first_global: Int, extended: Bool) -> Result[sections.Tables, failure.LinkError] {
  let strings = strtab.build([item.name for item in entries])
  var parts = [pack.padding(24)?]
  var xindex: List[Int] = []
  if extended { xindex += [0] }
  for item in entries {
    parts += [encode(item, strings)?]
    if extended { xindex += [if item.section and item.shndx >= abi.SHN_LORESERVE { item.shndx } else { 0 }] }
  }
  Ok(sections.Tables(symtab: bytes.concat(parts), strtab: strings.data, first_global: first_global, xindex: xindex))
}

## Builds .symtab and .strtab from a resolved and laid-out link. The null symbol comes first, then one section symbol per
## output section and table. Input section symbols are replaced by those. Locals follow: --discard-all drops them;
## --retain-symbols-file keeps only the named globals; .L names are left out under --discard-locals and always in
## mergeable sections; symbols of sections not in the output are left out. Then the global symbols, hidden or internal
## visibility ones written local, as the donor does. An undefined symbol that nothing defines is written once with its
## binding.
export pure build(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, rules: Rules = Rules()) -> Result[sections.Tables, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, rules, false)?
  let sections_entries = section_symbols(layout, rules.headers)
  let extended = rules.headers and 1 + layout.chunks.len() + 3 >= abi.SHN_LORESERVE
  encode_table(sections_entries + gathered.locals + gathered.globals, 1 + sections_entries.len() + gathered.locals.len(), extended)
}

## Builds the symbol table of an output with --emit-relocs. Every section header, including .symtab, .strtab and, when
## headers exist, .shstrtab, has a section symbol at its own index, so a relocation can name a section by its index;
## index and undefined map each input symbol to its entry, with 0 for a symbol that has none. rules are as in build.
export pure build_emitted(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, rules: Rules = Rules()) -> Result[Emitted, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, rules, true)?
  let sections_entries = section_symbols(layout, rules.headers)
  let base = 1 + sections_entries.len()
  let first_global = base + gathered.locals.len()
  let extended = rules.headers and 1 + layout.chunks.len() + 3 >= abi.SHN_LORESERVE
  let tables = encode_table(sections_entries + gathered.locals + gathered.globals, first_global, extended)?
  var index = [[0 for _ in range(object.symbol_count(unit.symbols))] for unit in resolution.objects]
  for owner, positions in gathered.local_position {
    for symbol_index, position in positions {
      if position >= 0 { index[owner][symbol_index] = base + position }
    }
  }
  for owner, positions in gathered.global_position {
    for symbol_index, position in positions {
      if position >= 0 { index[owner][symbol_index] = first_global + position }
    }
  }
  var undefined_map: Map[Int] = {}
  for owner, unit in resolution.objects {
    let table = unit.symbols
    for symbol_index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, symbol_index)
      if tag != object.PLACE_UNDEFINED { continue }
      let name = symnames.symbol_key_at(table, symbol_index)
      if let Ok(position) = gathered.undefined_position.get(name) { undefined_map[name] = first_global + position }
    }
  }
  Ok(Emitted(tables: tables, index: index, undefined: undefined_map))
}
