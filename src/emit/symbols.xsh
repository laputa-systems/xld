##! The output symbol table. Order: the null symbol, each object's local symbols in input order, then the global symbols.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.emit.pack
use src.emit.sections
use src.emit.strtab
use src.layout.arrange
use src.layout.tls as thread

const VISIBILITY_INTERNAL = 1
const VISIBILITY_HIDDEN = 2

type Entry = {name: Str, info: Int, shndx: Int, value: Int, size: Int}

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

pure in_section(resolution: plan.Resolution, layout: plan.Layout, shndx: List[List[Int]], site: plan.Site, owner: Int, section: Int, in_file: Bool) -> Result[Placement?, failure.LinkError] {
  var base = layout.addresses[owner][section]
  if base == null and in_file { base = layout.positions[owner][section] }
  if base == null { return Ok(null) }
  let address = if in_file { arrange.symbol_in_file(resolution, layout, site)? } else { arrange.symbol_address(resolution, layout, site)? }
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

pure entry(symbol: object.Symbol, bind: Int, at: Placement) -> Entry {
  Entry(name: symbol.name, info: bind * 16 + symbol.kind, shndx: at.shndx, value: at.value, size: if at.shndx == abi.SHN_UNDEF { 0 } else { symbol.size })
}

pure encode(item: Entry, strings: strtab.Table) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(strtab.offset(strings, item.name), 4)?, pack.field(item.info, 1)?, pack.field(0, 1)?, pack.field(item.shndx, 2)?,
    pack.word(item.value), pack.field(item.size, 8)?,
  ]))
}

type Collected = {locals: List[Entry], globals: List[Entry], local_position: List[List[Int]], global_position: List[List[Int]], weak_position: Map[Int]}

## The output symbol table with the index each input symbol has in it, for --emit-relocs. Section header i has a section
## symbol at index i, followed by the locals and then the globals.
export type Emitted = {tables: sections.Tables, index: List[List[Int]], weak: Map[Int]}

pure mergeable_place(resolution: plan.Resolution, owner: Int, symbol: object.Symbol) -> Bool {
  match symbol.place {
    object.InSection(section) => resolution.objects[owner].sections[section].flags.word_and(abi.SHF_MERGE) != 0
    object.InObject(other, section) => resolution.objects[other].sections[section].flags.word_and(abi.SHF_MERGE) != 0
    else => false
  }
}

pure skipped_local(resolution: plan.Resolution, owner: Int, symbol: object.Symbol, discard_locals: Bool) -> Bool {
  if symbol.kind == abi.STT_SECTION or symbol.place is object.Undefined { return true }
  if !symbol.name.starts_with(".L") { return false }
  if discard_locals { return true }
  mergeable_place(resolution, owner, symbol)
}

# Collects the local and global symbol entries of every object. Section and discarded-symbol locals are left out; a
# .L name is kept only when discard_locals is false and it is in an ordinary section. An undefined symbol that nothing
# defines is written once with its binding, and a weak one gets its index for --emit-relocs. Global symbols with hidden
# or internal visibility are written local, as the donor does.
pure collect_entries(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool, discard_locals: Bool) -> Result[Collected, failure.LinkError] {
  let shndx = sections.indices(resolution, layout)
  var locals: List[Entry] = []
  var globals: List[Entry] = []
  var undefined_seen: Map[Bool] = {}
  var local_position = [[-1 for _ in unit.symbols] for unit in resolution.objects]
  var global_position = [[-1 for _ in unit.symbols] for unit in resolution.objects]
  var weak_position: Map[Int] = {}
  for owner, unit in resolution.objects {
    for index, symbol in unit.symbols {
      if index < unit.first_global {
        if skipped_local(resolution, owner, symbol, discard_locals) { continue }
        let at = placement(resolution, layout, shndx, plan.Site(object: owner, symbol: index), in_file)?
        if at != null {
          local_position[owner][index] = locals.len()
          locals += [entry(symbol, abi.STB_LOCAL, at)]
        }
        continue
      }
      if symbol.place is object.Undefined {
        if symbol.name not in resolution.sites and symbol.name not in undefined_seen {
          undefined_seen[symbol.name] = true
          if symbol.bind == abi.STB_WEAK { weak_position[symbol.name] = globals.len() }
          globals += [entry(symbol, symbol.bind, Placement(shndx: abi.SHN_UNDEF, value: 0))]
        }
        continue
      }
      let defining = resolution.sites.get(symbol.name)
      guard let site = defining else { continue }
      if site.object != owner or site.symbol != index { continue }
      let at = placement(resolution, layout, shndx, site, in_file)?
      if at == null { continue }
      if symbol.visibility == VISIBILITY_HIDDEN or symbol.visibility == VISIBILITY_INTERNAL {
        local_position[owner][index] = locals.len()
        locals += [entry(symbol, abi.STB_LOCAL, at)]
      } else {
        global_position[owner][index] = globals.len()
        globals += [entry(symbol, symbol.bind, at)]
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

## Builds .symtab and .strtab from a resolved and laid-out link. Left out: section symbols, .L names unless discard_locals is
## false (and a .L name in a mergeable section is left out either way), and symbols of sections that are not in the output.
## An undefined symbol that nothing defines is written once with its binding. Global symbols with hidden or internal
## visibility are written local, as the donor does.
export pure build(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, discard_locals: Bool = true) -> Result[sections.Tables, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, discard_locals)?
  encode_table(gathered.locals + gathered.globals, 1 + gathered.locals.len())
}

## Builds the symbol table of an output with --emit-relocs. Every section header, including .symtab, .strtab and
## .shstrtab, has a section symbol at its own index, so a relocation can name a section by its index; index and weak map
## each input symbol to its entry, with 0 for a symbol that has none. discard_locals is as in build.
export pure build_emitted(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false, discard_locals: Bool = true) -> Result[Emitted, failure.LinkError] {
  let gathered = collect_entries(resolution, layout, in_file, discard_locals)?
  var sections_entries: List[Entry] = []
  for position, chunk in layout.chunks {
    sections_entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, shndx: position + 1, value: chunk.address, size: 0)]
  }
  for offset in range(3) {
    sections_entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, shndx: layout.chunks.len() + 1 + offset, value: 0, size: 0)]
  }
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
        if let Ok(position) = gathered.weak_position.get(symbol.name) { weak[symbol.name] = first_global + position }
      }
    }
  }
  Ok(Emitted(tables: tables, index: index, weak: weak))
}
