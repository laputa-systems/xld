##! Assigns every loaded input section an output section, a file offset and an address.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.initfini
use src.layout.notes
use src.linker.buildid
use src.linker.ehframe

const IMAGE_BASE = 2097152
const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const MERGED_NAMES = [".text", ".rodata", ".data", ".bss"]
const DROPPED_NAMES = [".note.GNU-stack"]
const SHT_LLVM_ADDRSIG = 1879002115
const NOT_LOADED = 4

pure page_size(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => 4096
    request.Arm64 => 65536
  }
}

## Rounds value up to a power of two.
export pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure output_name(name: Str, kind: Int) -> Str {
  let array = initfini.output_name(name, kind)
  if array != null { return array }
  for base in MERGED_NAMES {
    if name == base or name.starts_with(base + ".") { return base }
  }
  name
}

# Sections with equal rank share a segment. The order is read-only, code, data, zero-filled data, and last the sections
# that are in the file but not in memory.
pure rank(kind: Int, flags: Int) -> Int {
  if flags.word_and(abi.SHF_ALLOC) == 0 { return NOT_LOADED }
  if flags.word_and(abi.SHF_EXECINSTR) != 0 { return 1 }
  if flags.word_and(abi.SHF_WRITE) == 0 { return 0 }
  if kind == abi.SHT_NOBITS { 3 } else { 2 }
}

pure admitted(unit: object.Object, section: object.Section) -> Result[Bool, failure.LinkError] {
  if section.kind == SHT_LLVM_ADDRSIG { return Ok(false) }
  if section.kind == abi.SHT_NULL or (section.size == 0 and unit.name == "<linker>") or section.kind == abi.SHT_SYMTAB or section.kind == abi.SHT_STRTAB or section.kind == abi.SHT_RELA { return Ok(false) }
  if section.flags.word_and(abi.SHF_EXCLUDE) != 0 or section.name in DROPPED_NAMES { return Ok(false) }
  # An identifier from an earlier link is not this output's.
  if section.name == buildid.SECTION and unit.name != "<linker>" { return Ok(false) }
  if section.flags.word_and(abi.SHF_ALLOC) == 0 {
    if section.kind != abi.SHT_PROGBITS or section.flags.word_and(abi.SHF_TLS) != 0 { return Err(failure.unsupported(f"{unit.name}: section {section.name} of type {section.kind} that is not loaded")) }
    return Ok(true)
  }
  if section.flags.word_and(abi.SHF_TLS) != 0 { return Err(failure.unsupported(f"{unit.name}: thread-local section {section.name}")) }
  if section.flags.word_and(abi.SHF_WRITE) != 0 and section.flags.word_and(abi.SHF_EXECINSTR) != 0 { return Err(failure.unsupported(f"{unit.name}: section {section.name} that is writable and executable")) }
  if section.kind != abi.SHT_PROGBITS and section.kind != abi.SHT_NOBITS and section.kind != abi.SHT_NOTE and initfini.output_name(section.name, section.kind) == null and section.name != ".eh_frame" { return Err(failure.unsupported(f"{unit.name}: section {section.name} of type {section.kind}")) }
  Ok(true)
}

pure gather(objects: List[object.Object]) -> Result[List[plan.Chunk], failure.LinkError] {
  var chunks: List[plan.Chunk] = []
  var known: Map[Int] = {}
  for object_index, unit in objects {
    for section_index, section in unit.sections {
      if !admitted(unit, section)? { continue }
      let name = output_name(section.name, section.kind)
      let section_rank = rank(section.kind, section.flags)
      let key = f"{section_rank} {name}"
      if key not in known {
        known[key] = chunks.len()
        chunks += [plan.Chunk(name: name, kind: section.kind, flags: 0, align: 1, address: 0, offset: 0, size: 0, pieces: [])]
      }
      let at = known.get(key) ?? 0
      let offset = align_up(chunks[at].size, section.align)
      chunks[at].flags = chunks[at].flags.word_or(section.flags.word_and(7))
      chunks[at].align = if section.align > chunks[at].align { section.align } else { chunks[at].align }
      chunks[at].size = offset + section.size
      chunks[at].pieces += [plan.Piece(object: object_index, section: section_index, offset: offset)]
      if section.kind != abi.SHT_NOBITS { chunks[at].kind = section.kind }
    }
  }
  let ordered = [initfini.ordered(chunk, objects) for chunk in chunks]
  Ok(ordered |> sort-by { |chunk| rank(chunk.kind, chunk.flags) })
}

pure segment_flags(section_rank: Int) -> Int {
  if section_rank == 0 { return abi.PF_R }
  if section_rank == 1 { return abi.PF_R + abi.PF_X }
  abi.PF_R + abi.PF_W
}

## Lays out a static executable. Segments with different permissions never share a page.
export pure arrange(resolution: plan.Resolution, machine: request.Machine, limits: request.Limits) -> Result[plan.Layout, failure.LinkError] {
  let page = page_size(machine)
  var chunks = gather(resolution.objects)?
  var ranks: List[Int] = [0]
  for chunk in chunks {
    if rank(chunk.kind, chunk.flags) == NOT_LOADED { continue }
    let group = if rank(chunk.kind, chunk.flags) == 3 { 2 } else { rank(chunk.kind, chunk.flags) }
    if group not in ranks { ranks += [group] }
  }
  let table = chunks |> where .name == ehframe.HEADER_NAME
  let extra = if table.is_empty() { 1 } else { 2 }
  let headers = HEADER_SIZE + PROGRAM_HEADER_SIZE * (ranks.len() + extra + notes.segments(chunks).len())
  var segments: List[plan.Segment] = [plan.Segment(kind: abi.PT_LOAD, flags: abi.PF_R, offset: 0, address: IMAGE_BASE, file_size: headers, memory_size: headers, align: page)]
  var addresses: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var positions: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var offset = headers
  var address = IMAGE_BASE + headers
  var current = 0
  for index in range(chunks.len()) {
    let chunk = chunks[index]
    let own_rank = rank(chunk.kind, chunk.flags)
    if own_rank == NOT_LOADED {
      # In the file after every loaded section, in no segment, at address 0.
      offset = align_up(offset, chunk.align)
      chunks[index].address = 0
      chunks[index].offset = offset
      for piece in chunk.pieces { positions[piece.object][piece.section] = piece.offset }
      offset += chunk.size
      if offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
      continue
    }
    let group = if own_rank == 3 { 2 } else { own_rank }
    if chunk.align > page { return Err(failure.unsupported(f"section {chunk.name} with alignment {chunk.align}")) }
    if group != current {
      current = group
      # The address keeps the file offset's position within a page, so the file needs no padding.
      address = align_up(address, page) + offset % page
      segments += [plan.Segment(kind: abi.PT_LOAD, flags: segment_flags(group), offset: offset, address: address, file_size: 0, memory_size: 0, align: page)]
    }
    let start = align_up(address, chunk.align)
    if own_rank != 3 { offset += start - address }
    address = start + chunk.size
    chunks[index].address = start
    chunks[index].offset = offset
    for piece in chunk.pieces { addresses[piece.object][piece.section] = start + piece.offset }
    if own_rank != 3 { offset += chunk.size }
    if offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
    let last = segments.len() - 1
    segments[last].file_size = offset - segments[last].offset
    segments[last].memory_size = address - segments[last].address
  }
  segments += notes.segments(chunks)
  if !table.is_empty() {
    let found = chunks |> where .name == ehframe.HEADER_NAME
    segments += [plan.Segment(kind: abi.PT_GNU_EH_FRAME, flags: abi.PF_R, offset: found[0].offset, address: found[0].address, file_size: found[0].size, memory_size: found[0].size, align: 4)]
  }
  segments += [plan.Segment(kind: abi.PT_GNU_STACK, flags: abi.PF_R + abi.PF_W, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 16)]
  Ok(plan.Layout(chunks: chunks, segments: segments, addresses: addresses, file_size: offset, positions: positions))
}

type Edges = {start: Int, end: Int}

pure edges(layout: plan.Layout, name: Str) -> Result[Edges, failure.LinkError] {
  let named = layout.chunks |> where .name == name
  if named.is_empty() { return Err(failure.unsupported(f"boundary symbol for section {name}, which is not in the output")) }
  let last = named[named.len() - 1]
  Ok(Edges(start: named[0].address, end: last.address + last.size))
}

# The end of the last chunk that has every flag in required and, when contents is set, file contents. With none, the end of the headers.
pure image_edge(layout: plan.Layout, required: Int, contents: Bool) -> Int {
  var edge = layout.segments[0].address + layout.segments[0].memory_size
  for chunk in layout.chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or chunk.flags.word_and(required) != required or (contents and chunk.kind == abi.SHT_NOBITS) { continue }
    if chunk.address + chunk.size > edge { edge = chunk.address + chunk.size }
  }
  edge
}

# The first zero-filled chunk's address; with none, where the contents end.
pure bss_start(layout: plan.Layout) -> Int {
  let zero = layout.chunks |> where .kind == abi.SHT_NOBITS
  if zero.is_empty() { image_edge(layout, 0, true) } else { zero[0].address }
}

pure section_address(resolution: plan.Resolution, layout: plan.Layout, owner: Int, index: Int, symbol: object.Symbol, in_file: Bool) -> Result[Int, failure.LinkError] {
  var base = layout.addresses[owner][index]
  if base == null and in_file { base = layout.positions[owner][index] }
  let unit = resolution.objects[owner]
  if base == null { return Err(failure.unsupported(f"{unit.name}: symbol {symbol.name} in section {unit.sections[index].name}, which is not loaded")) }
  Ok(base + symbol.value)
}

## The run-time address of a defined symbol.
export pure symbol_address(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Result[Int, failure.LinkError] {
  address_of(resolution, layout, site, false)
}

## Like symbol_address, and a symbol in a section that is in the file but not in memory has its offset in that section.
## Only the relocations of such sections may use it.
export pure symbol_in_file(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Result[Int, failure.LinkError] {
  address_of(resolution, layout, site, true)
}

pure address_of(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site, in_file: Bool) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[site.object]
  let symbol = unit.symbols[site.symbol]
  match symbol.place {
    object.Absolute => Ok(symbol.value)
    object.InSection(index) => section_address(resolution, layout, site.object, index, symbol, in_file)
    object.InObject(owner, index) => section_address(resolution, layout, owner, index, symbol, in_file)
    object.Undefined => Ok(0)
    object.Common => Err(failure.unsupported(f"{unit.name}: common symbol {symbol.name} used as a definition"))
    object.ChunkStart(name) => Ok(edges(layout, name)?.start)
    object.ChunkEnd(name) => Ok(edges(layout, name)?.end)
    object.ImageStart => Ok(layout.segments[0].address)
    object.ImageEnd => Ok(image_edge(layout, 0, false))
    object.TextEnd => Ok(image_edge(layout, abi.SHF_EXECINSTR, false))
    object.DataEnd => Ok(image_edge(layout, 0, true))
    object.BssStart => Ok(bss_start(layout))
  }
}
