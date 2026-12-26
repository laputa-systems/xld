##! The output symbol table. Order: the null symbol, one section symbol per output section and table, each object's local
##! symbols in input order, then the global symbols.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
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
  import_names: Map[Str] = {},
}

type Entry = {name: Str, info: Int, shndx: Int, value: Int, size: Int, other: Int = 0}

type Placement = {shndx: Int, value: Int}

# The first or last output section called name, for the symbols that mark its edges.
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
  Ok(Placement(shndx: found, value: address))
}

pure placed_in_file(layout: plan.Layout, owner: Int, section: Int) -> Int? {
  if owner >= layout.positions.len() { return null }
  let row = layout.positions[owner]
  if section >= row.len() { return null }
  row[section]
}

pure in_section(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], site: plan.Site, owner: Int, section: Int, in_file: Bool) -> Result[Placement?, failure.LinkError] {
  let loaded = layout.addresses[owner][section]
  let placed = placed_in_file(layout, owner, section)
  if loaded == null and placed == null { return Ok(null) }
  let address = if loaded == null or in_file { arrange.symbol_in_file(resolution, layout, site)? } else { arrange.symbol_address(resolution, layout, site)? }
  # A thread-local symbol's value is its offset in the template, not an address.
  let template = thread.segment(layout)
  let thread_local = resolution.objects[site.object].symbols[site.symbol].kind == abi.STT_TLS
  Ok(Placement(shndx: shndx[owner][section], value: if thread_local and template != null { address - thread.block_start(template) } else { address }))
}

# Where a defined symbol is in the output, or null when it has no place there: its section was discarded or never loaded.
pure placement(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], site: plan.Site, in_file: Bool) -> Result[Placement?, failure.LinkError] {
  let symbol = resolution.objects[site.object].symbols[site.symbol]
  match symbol.place {
    object.Absolute => Ok(Placement(shndx: abi.SHN_ABS, value: symbol.value))
    object.Undefined => Ok(Placement(shndx: abi.SHN_UNDEF, value: 0))
    object.Common => Ok(null)
    object.InSection(section) => in_section(resolution, layout, shndx, site, site.object, section, in_file)
    object.InObject(owner, section) => in_section(resolution, layout, shndx, site, owner, section, in_file)
    object.ChunkStart(name) => Ok(Placement(shndx: edge_index(layout, name, false), value: arrange.symbol_address(resolution, layout, site)?))
    object.ChunkEnd(name) => Ok(Placement(shndx: edge_index(layout, name, true), value: arrange.symbol_address(resolution, layout, site)?))
    else => edge_of_image(resolution, layout, site)
  }
}

pure entry(symbol: object.Symbol, bind: Int, at: Placement, other: Int = 0) -> Entry {
  Entry(name: symnames.base(symbol.name), info: bind * 16 + symbol.kind, shndx: at.shndx, value: at.value, size: if at.shndx == abi.SHN_UNDEF { 0 } else { symbol.size }, other: other)
}

pure undefined_entry(symbol: object.Symbol, name: Str, bind: Int) -> Entry {
  Entry(name: name, info: bind * 16 + symbol.kind, shndx: abi.SHN_UNDEF, value: 0, size: 0)
}

pure encode(item: Entry, strings: strtab.Table) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(strtab.offset(strings, item.name), 4)?, pack.field(item.info, 1)?, pack.field(item.other, 1)?, pack.field(item.shndx, 2)?,
    pack.word(item.value), pack.field(item.size, 8)?,
  ]))
}

type Collected = {locals: List[Entry], globals: List[Entry], local_position: List[List[Int]], global_position: List[List[Int]], weak_position: Map[Int]}

## The output symbol table with the index each input symbol has in it, for --emit-relocs. Section header i has a section
## symbol at index i, followed by the locals and then the globals.
export type Emitted = {tables: sections.Tables, index: List[List[Int]], weak: Map[Int]}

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
    if last > first { names += [data[first..last].utf8() ?? data[first..last].decode_lossy()] }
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
  name.starts_with(".L") or bytes.from_text(name) == b"L0\x01"
}

pure mergeable(resolution: plan.Resolution, unit: object.Object, symbol: object.Symbol) -> Bool {
  match symbol.place {
    object.InSection(index) => unit.sections[index].flags.word_and(abi.SHF_MERGE) != 0
    object.InObject(owner, index) => resolution.objects[owner].sections[index].flags.word_and(abi.SHF_MERGE) != 0
    else => false
  }
}

const LINKER = "<linker>"

# Whether the symbol is the global stand-in for a PLT entry in the linker's own object. Those resolve calls in the
# objects, but the donor writes the imported symbol as undefined in .symtab.
pure plt_stub(resolution: plan.Resolution, owner: Int, symbol: object.Symbol) -> Bool {
  let unit = resolution.objects[owner]
  if unit.name != LINKER or symbol.kind != abi.STT_FUNC or symbol.visibility != 0 { return false }
  match symbol.place {
    object.InSection(section) => section < unit.sections.len() and unit.sections[section].name == ".plt"
    else => false
  }
}

pure stub_site(resolution: plan.Resolution, site: plan.Site) -> Bool {
  if site.object < 0 or site.object >= resolution.objects.len() { return false }
  let unit = resolution.objects[site.object]
  if site.symbol < 0 or site.symbol >= unit.symbols.len() { return false }
  plt_stub(resolution, site.object, unit.symbols[site.symbol])
}

# The st_other byte of a defined symbol's entry: input symbols keep their visibility, as the donor copies it, while
# linker-synthesized symbols are written with default visibility.
pure symbol_other(resolution: plan.Resolution, owner: Int, symbol: object.Symbol) -> Int {
  if resolution.objects[owner].name == LINKER { return 0 }
  match symbol.place {
    object.InSection(_) => symbol.visibility
    object.InObject(_, _) => symbol.visibility
    else => 0
  }
}

# Collects the local and global symbol entries of every object under the rules. Section and discarded-symbol locals are
# left out; a .L name is kept only when rules.discard_locals is false and it is in an ordinary section. An undefined
# symbol that nothing defines is written once with its binding, and a weak one gets its index for --emit-relocs.
pure collect_entries(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool, rules: Rules) -> Result[Collected, failure.LinkError] {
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
  var local_position = [[-1 for _ in unit.symbols] for unit in resolution.objects]
  var global_position = [[-1 for _ in unit.symbols] for unit in resolution.objects]
  var weak_position: Map[Int] = {}
  for owner, unit in resolution.objects {
    for index, symbol in unit.symbols {
      if index < unit.first_global {
        if rules.discard_all or filter { continue }
        if symbol.kind == abi.STT_SECTION or symbol.place is object.Undefined { continue }
        if temporary(symbol.name) and (rules.discard_locals or mergeable(resolution, unit, symbol)) { continue }
        let at = placement(resolution, layout, shndx, plan.Site(object: owner, symbol: index), in_file)?
        if at != null {
          local_position[owner][index] = locals.len()
          locals += [entry(symbol, abi.STB_LOCAL, at, symbol_other(resolution, owner, symbol))]
        }
        continue
      }
      if plt_stub(resolution, owner, symbol) {
        let name = symnames.symbol_key(symbol)
        if filter and symbol.name not in kept { continue }
        if name not in undefined_seen {
          undefined_seen[name] = true
          if symbol.bind == abi.STB_WEAK { weak_position[name] = globals.len() }
          let shown = rules.import_names.get(name) ?? symnames.base(symbol.name)
          globals += [undefined_entry(symbol, shown, symbol.bind)]
        }
        continue
      }
      if symbol.place is object.Undefined {
        let name = symnames.symbol_key(symbol)
        if filter and symbol.name not in kept { continue }
        var defined = false
        match resolution.sites.get(name) {
          Ok(site) => { if !stub_site(resolution, site) { defined = true } }
          Err(_) => ()
        }
        if !defined and name not in undefined_seen {
          undefined_seen[name] = true
          if symbol.bind == abi.STB_WEAK { weak_position[name] = globals.len() }
          let shown = rules.import_names.get(name) ?? symnames.base(symbol.name)
          globals += [undefined_entry(symbol, shown, symbol.bind)]
        }
        continue
      }
      let defining = resolution.sites.get(symnames.symbol_key(symbol))
      guard let site = defining else { continue }
      if site.object != owner or site.symbol != index { continue }
      if filter and symbol.name not in kept { continue }
      let at = placement(resolution, layout, shndx, site, in_file)?
      if at == null { continue }
      if symbol.visibility == VISIBILITY_HIDDEN or symbol.visibility == VISIBILITY_INTERNAL or symbol.name in resolution.localized {
        local_position[owner][index] = locals.len()
        locals += [entry(symbol, abi.STB_LOCAL, at, symbol_other(resolution, owner, symbol))]
      } else {
        global_position[owner][index] = globals.len()
        globals += [entry(symbol, symbol.bind, at, symbol_other(resolution, owner, symbol))]
      }
    }
  }
  Ok(Collected(locals: locals, globals: globals, local_position: local_position, global_position: global_position, weak_position: weak_position))
}

pure encode_table(entries: List[Entry], first_global: Int) -> Result[sections.Tables, failure.LinkError] {
  let strings = strtab.build([item.name for item in entries])
  var parts = [pack.padding(24)?]
  for item in entries { parts += [encode(item, strings)?] }
  Ok(sections.Tables(symtab: bytes.concat(parts), strtab: strings.data, first_global: first_global))
}

## Builds .symtab and .strtab from a resolved and laid-out link. The null symbol comes first, then one section symbol per
## output section and table. Input section symbols are replaced by those. Locals follow: --discard-all drops them;
## --retain-symbols-file keeps only the named globals; .L names are left out under --discard-locals and always in
## mergeable sections; symbols of sections not in the output are left out. Then the global symbols, hidden or internal
## visibility ones written local, as the donor does. An undefined symbol that nothing defines is written once with its
## binding.
export pure build(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, rules: Rules = Rules()) -> Result[sections.Tables, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, rules)?
  let sections_entries = section_symbols(layout, rules.headers)
  encode_table(sections_entries + gathered.locals + gathered.globals, 1 + sections_entries.len() + gathered.locals.len())
}

## Builds the symbol table of an output with --emit-relocs. Every section header, including .symtab, .strtab and, when
## headers exist, .shstrtab, has a section symbol at its own index, so a relocation can name a section by its index;
## index and weak map each input symbol to its entry, with 0 for a symbol that has none. rules are as in build.
export pure build_emitted(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, rules: Rules = Rules()) -> Result[Emitted, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, rules)?
  let sections_entries = section_symbols(layout, rules.headers)
  let base = 1 + sections_entries.len()
  let first_global = base + gathered.locals.len()
  let tables = encode_table(sections_entries + gathered.locals + gathered.globals, first_global)?
  var index = [[0 for _ in unit.symbols] for unit in resolution.objects]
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
  var weak: Map[Int] = {}
  for owner, unit in resolution.objects {
    for symbol_index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[symbol_index]
      if symbol.place is object.Undefined and symbol.bind == abi.STB_WEAK {
        let name = symnames.symbol_key(symbol)
        if let Ok(position) = gathered.weak_position.get(name) { weak[name] = first_global + position }
      }
    }
  }
  Ok(Emitted(tables: tables, index: index, weak: weak))
}
