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

## Builds .symtab and .strtab from a resolved and laid-out link. Left out: section symbols, .L names, symbols of sections
## that are not in the output, and every undefined symbol except a weak one that nothing defines. Global symbols with hidden
## or internal visibility are written local, as the donor does.
export pure build(resolution: plan.Resolution, layout: plan.Layout, in_file: Bool = false) -> Result[sections.Tables, failure.LinkError] {
  let shndx = sections.indices(resolution, layout)
  var locals: List[Entry] = []
  var globals: List[Entry] = []
  var weak_seen: Map[Bool] = {}
  for owner, unit in resolution.objects {
    for index, symbol in unit.symbols {
      if index < unit.first_global {
        if symbol.kind == abi.STT_SECTION or symbol.name.starts_with(".L") or symbol.place is object.Undefined { continue }
        let at = placement(resolution, layout, shndx, plan.Site(object: owner, symbol: index), in_file)?
        if at != null { locals += [entry(symbol, abi.STB_LOCAL, at)] }
        continue
      }
      if symbol.place is object.Undefined {
        if symbol.bind == abi.STB_WEAK and symbol.name not in resolution.sites and symbol.name not in weak_seen {
          weak_seen[symbol.name] = true
          globals += [entry(symbol, abi.STB_WEAK, Placement(shndx: abi.SHN_UNDEF, value: 0))]
        }
        continue
      }
      let defining = resolution.sites.get(symbol.name)
      guard let site = defining else { continue }
      if site.object != owner or site.symbol != index { continue }
      let at = placement(resolution, layout, shndx, site, in_file)?
      if at == null { continue }
      if symbol.visibility == VISIBILITY_HIDDEN or symbol.visibility == VISIBILITY_INTERNAL {
        locals += [entry(symbol, abi.STB_LOCAL, at)]
      } else {
        globals += [entry(symbol, symbol.bind, at)]
      }
    }
  }
  let all = locals + globals
  let strings = strtab.build([item.name for item in all])
  var parts = [pack.padding(24)?]
  for item in all { parts += [encode(item, strings)?] }
  Ok(sections.Tables(symtab: bytes.concat(parts), strtab: strings.data, first_global: 1 + locals.len()))
}
