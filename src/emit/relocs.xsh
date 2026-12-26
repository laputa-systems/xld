##! Relocation sections of a static output with --emit-relocs.
##!
##! Each output section with kept relocations gains a `.rela` section after the layout. An entry's offset is the output
##! address of the field, its symbol index names a section symbol or an input symbol in the output `.symtab`, and its
##! addend absorbs the offset of a section symbol's target. Relocations of the linker's own tables are left out except
##! those of `.eh_frame`, whose records came from the inputs.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.emit.pack
use src.emit.sections
use src.emit.symbols
use src.reloc.apply

const RELA_SIZE = 24
const SHF_INFO_LINK = 64
const LINKER = "<linker>"
const EH_FRAME = ".eh_frame"

# An input section's place in the output: the section header index of its output section, and its offset in it.
type Spot = {shndx: Int, offset: Int}

# An emitted relocation's symbol index and addend.
type Target = {index: Int, addend: Int}

## The layout with its relocation sections filled in, and the symbol table that indexes them.
export type Prepared = {layout: plan.Layout, tables: sections.Tables}

pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure spots_of(resolution: plan.Resolution, layout: plan.Layout) -> List[List[Spot]] {
  var spots = [[Spot(shndx: 0, offset: 0) for _ in unit.sections] for unit in resolution.objects]
  for position, chunk in layout.chunks {
    for piece in chunk.pieces { spots[piece.object][piece.section] = Spot(shndx: position + 1, offset: piece.offset) }
  }
  spots
}

# The linker's own tables are not in the input, so neither are their relocations; the merged unwind records are.
pure emitted_section(resolution: plan.Resolution, piece: plan.Piece) -> Bool {
  let unit = resolution.objects[piece.object]
  if unit.name != LINKER { return true }
  unit.sections[piece.section].name == EH_FRAME
}

pure count_relocations(resolution: plan.Resolution, chunk: plan.Chunk) -> Int {
  var count = 0
  for piece in chunk.pieces {
    if emitted_section(resolution, piece) { count += resolution.objects[piece.object].relocations[piece.section].len() }
  }
  count
}

pure place_spot(resolution: plan.Resolution, spots: List[List[Spot]], object_index: Int, symbol: object.Symbol) -> Spot {
  match symbol.place {
    object.InSection(section) => spots[object_index][section]
    object.InObject(owner, section) => if owner < spots.len() and section < spots[owner].len() { spots[owner][section] } else { Spot(shndx: 0, offset: 0) }
    else => Spot(shndx: 0, offset: 0)
  }
}

pure section_target(spot: Spot, addend: Int, value: Int) -> Target {
  if spot.shndx == 0 { return Target(index: 0, addend: 0) }
  Target(index: spot.shndx, addend: addend + spot.offset + value)
}

pure symbol_ref(resolution: plan.Resolution, spots: List[List[Spot]], emitted: symbols.Emitted, object_index: Int, symbol_index: Int, addend: Int) -> Target {
  let unit = resolution.objects[object_index]
  if symbol_index < 0 or symbol_index >= unit.symbols.len() { return Target(index: 0, addend: addend) }
  # An input object's symbol 0 is the null symbol; the linker's object numbers its part symbols from 0.
  if symbol_index == 0 and unit.name != LINKER { return Target(index: 0, addend: addend) }
  let symbol = unit.symbols[symbol_index]
  if symbol.kind == abi.STT_SECTION {
    let spot = place_spot(resolution, spots, object_index, symbol)
    if spot.shndx == 0 {
      if symbol.place is object.Absolute { return Target(index: 0, addend: addend + symbol.value) }
      return Target(index: 0, addend: 0)
    }
    return section_target(spot, addend, symbol.value)
  }
  var index = 0
  if symbol_index < unit.first_global {
    index = emitted.index[object_index][symbol_index]
  } else {
    match resolution.sites.get(symbol.name) {
      Ok(site) => { index = emitted.index[site.object][site.symbol] }
      Err(_) => {
        match emitted.undefined.get(symbol.name) {
          Ok(found) => { index = found }
          Err(_) => ()
        }
      }
    }
  }
  if index != 0 { return Target(index: index, addend: addend) }
  Target(index: 0, addend: 0)
}

pure emitted_source(entry: object.Relocation) -> object.SourceRelocation {
  var origin = object.SourceRelocation(offset: entry.offset, kind: entry.kind, symbol: entry.symbol, addend: entry.addend)
  if let found = entry.source { origin = found }
  origin
}

pure encode_relocation(resolution: plan.Resolution, spots: List[List[Spot]], emitted: symbols.Emitted, chunk: plan.Chunk, piece: plan.Piece, entry: object.Relocation, kind: Int) -> Result[Bytes, failure.LinkError] {
  let origin = emitted_source(entry)
  let target = symbol_ref(resolution, spots, emitted, piece.object, origin.symbol, origin.addend)
  let offset = chunk.address + piece.offset + origin.offset
  Ok(bytes.concat([
    pack.word(offset), pack.field(kind, 4)?, pack.field(target.index, 4)?, pack.word(target.addend),
  ]))
}

pure encode_chunk(resolution: plan.Resolution, layout: plan.Layout, spots: List[List[Spot]], emitted: symbols.Emitted, chunk: plan.Chunk) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  for piece in chunk.pieces {
    if !emitted_section(resolution, piece) { continue }
    let entries = resolution.objects[piece.object].relocations[piece.section]
    let kinds = apply.emitted_kinds(resolution, layout, piece.object, piece.section)?
    for index, entry in entries {
      parts += [encode_relocation(resolution, spots, emitted, chunk, piece, entry, kinds[index])?]
    }
  }
  Ok(bytes.concat(parts))
}

## Adds a `.rela` section for each output section that has relocations, sized and filled for the finished layout, and
## builds the symbol table with section symbols that those relocations name.
export pure prepare(resolution: plan.Resolution, layout: plan.Layout, rules: symbols.Rules = symbols.Rules()) -> Result[Prepared, failure.LinkError] {
  var shell: List[plan.Chunk] = []
  var targets: List[Int] = []
  var offset = layout.file_size
  for position, chunk in layout.chunks {
    let count = count_relocations(resolution, chunk)
    if count == 0 { continue }
    offset = align_up(offset, 8)
    shell += [plan.Chunk(
      name: f".rela{chunk.name}", kind: abi.SHT_RELA, flags: SHF_INFO_LINK, align: 8,
      address: 0, offset: offset, size: count * RELA_SIZE, pieces: [], entry_size: RELA_SIZE, info: position + 1,
    )]
    targets += [position]
    offset += count * RELA_SIZE
  }
  let total = layout.chunks.len() + shell.len()
  var linked_shell: List[plan.Chunk] = []
  for chunk in shell { linked_shell += [{...chunk, link: total + 1}] }
  let extended = {...layout, chunks: layout.chunks + linked_shell, file_size: offset}
  let emitted = symbols.build_emitted(resolution, extended, false, rules)?
  let spots = spots_of(resolution, extended)
  var chunks = layout.chunks
  for index, target in targets {
    let chunk = linked_shell[index]
    let data = encode_chunk(resolution, extended, spots, emitted, layout.chunks[target])?
    if data.len() != chunk.size { return Err(failure.malformed(LINKER, f"{chunk.name} has {data.len()} bytes where its size is {chunk.size}")) }
    chunks += [{...chunk, contents: data}]
  }
  Ok(Prepared(layout: {...extended, chunks: chunks}, tables: emitted.tables))
}
