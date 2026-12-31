##! Serializes a finished layout into the output file's bytes: relocation (`relocate`), chunk and program-header packing
##! (`pack`), and the tables, headers and final bytes (`serialize`).

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.contracts.request
use src.emit.compressed
use src.emit.late
use src.emit.pack
use src.emit.relocs
use src.emit.sections
use src.emit.symbols
use src.layout.thunk_layout
use src.reloc.apply

const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const ET_EXEC = 2
const ET_DYN = 3

pure file_header(machine: request.Machine, entry: Int, segment_count: Int, tail: sections.Tail, pie: Bool, phdr_offset: Int = 64) -> Result[Bytes, failure.LinkError] {
  let code = match machine {
    request.Amd64 => 62
    request.Arm64 => 183
  }
  let file_type = if pie { ET_DYN } else { ET_EXEC }
  let table = if segment_count == 0 { 0 } else { phdr_offset }
  let shnum = if tail.count >= abi.SHN_LORESERVE { 0 } else { tail.count }
  let shstrndx = if tail.names_index >= abi.SHN_LORESERVE { abi.SHN_XINDEX } else { tail.names_index }
  Ok(bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    pack.field(file_type, 2)?, pack.field(code, 2)?, pack.field(1, 4)?, pack.word(entry), pack.word(table), pack.word(tail.table_offset), pack.field(0, 4)?,
    pack.field(HEADER_SIZE, 2)?, pack.field(PROGRAM_HEADER_SIZE, 2)?, pack.field(segment_count, 2)?, pack.field(tail.header_size, 2)?, pack.field(shnum, 2)?, pack.field(shstrndx, 2)?,
  ]))
}

pure program_header(segment: plan.Segment) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(segment.kind, 4)?, pack.field(segment.flags, 4)?, pack.word(segment.offset), pack.word(segment.address), pack.word(segment.physical ?? segment.address),
    pack.word(segment.file_size), pack.word(segment.memory_size), pack.word(segment.align),
  ]))
}

# One piece's bytes before padding: the linker's own late contents, zeroes for a NOBITS section, or the relocated section.
pure piece_contents(resolution: plan.Resolution, layout: plan.Layout, piece: plan.Piece) -> Result[Bytes, failure.LinkError] {
  let section = resolution.objects[piece.object].sections[piece.section]
  let computed = late.contents(resolution, layout, piece)?
  if computed != null { return Ok(computed ?? b"") }
  if section.kind == abi.SHT_NOBITS { return Ok(pack.padding(section.size)?) }
  apply.relocated(resolution, layout, piece.object, piece.section)
}

# A chunk's bytes from its relocated pieces: pieces separated by zero padding and the chunk padded to its size.
pure joined_pieces(chunk: plan.Chunk, pieces: List[Bytes]) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  var cursor = 0
  for index, piece in chunk.pieces {
    if piece.offset > cursor { parts += [pack.padding(piece.offset - cursor)?] }
    let contents = if index < pieces.len() { pieces[index] } else { b"" }
    parts += [contents]
    cursor = piece.offset + contents.len()
  }
  if chunk.size > cursor { parts += [pack.padding(chunk.size - cursor)?] }
  Ok(bytes.concat(parts))
}

pure literal_contents(chunk: plan.Chunk) -> Result[Bytes, failure.LinkError] {
  let literal = chunk.contents ?? b""
  if literal.len() != chunk.size { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} has {literal.len()} bytes where its size is {chunk.size}")) }
  Ok(literal)
}

pure chunk_contents(resolution: plan.Resolution, layout: plan.Layout, chunk: plan.Chunk) -> Result[Bytes, failure.LinkError] {
  if chunk.contents != null { return literal_contents(chunk) }
  var pieces: List[Bytes] = []
  for piece in chunk.pieces { pieces += [piece_contents(resolution, layout, piece)?] }
  joined_pieces(chunk, pieces)
}

pure gap(layout: plan.Layout, chunk: Int, base: Int, from: Int, to: Int) -> Result[Bytes, failure.LinkError] {
  if to <= from { return Ok(b"") }
  if from < base {
    let leading = pack.padding(base - from)?
    if to <= base { return Ok(leading) }
    return Ok(bytes.concat([leading, thunk_layout.fill_gap(layout, chunk, 0, to - base)?]))
  }
  thunk_layout.fill_gap(layout, chunk, from - base, to - base)
}

## The relocated bytes of the output section named name, before compression, or empty when there is none.
export pure section_bytes(resolution: plan.Resolution, layout: plan.Layout, name: Str) -> Result[Bytes, failure.LinkError] {
  for chunk in layout.chunks {
    if chunk.name == name { return Ok(chunk_contents(resolution, layout, chunk)?) }
  }
  Ok(b"")
}

pure aligned(value: Int, align: Int) -> Int {
  if align <= 1 { value } else { (value + align - 1) / align * align }
}

# Loaded chunks keep their layout offset; a section after the loaded contents may move when compression changes a size.
pure chunk_offset(chunk: plan.Chunk, cursor: Int) -> Int {
  if chunk.flags.word_and(abi.SHF_ALLOC) != 0 or chunk.offset >= cursor { chunk.offset } else { aligned(cursor, chunk.align) }
}

## One run of output bytes at a file offset.
export type Run = {offset: Int, data: Bytes}

## Every layout chunk relocated, before any chunk is placed, compressed or joined with others. pieces[i] holds the
## relocated bytes of each piece of layout.chunks[i] in piece order; a chunk with literal contents or of kind SHT_NOBITS
## has an empty list. tables is the section table `--emit-relocs` prepared, when it asked for one.
export type Relocated = {layout: plan.Layout, pieces: List[List[Bytes]], tables: sections.Tables?}

## Applies relocation to every chunk of the layout: the relocation stage of image emission. emit_relocs also prepares
## the `.rela` sections and their symbol table, and strip refuses it. Placement, compression and serialization are left
## to pack and serialize.
export pure relocate(resolution: plan.Resolution, layout: plan.Layout, strip: Bool, rules: symbols.Rules, emit_relocs: Bool) -> Result[Relocated, failure.LinkError] {
  var base_layout = layout
  var prepared: sections.Tables? = null
  if emit_relocs {
    if strip { return Err(failure.unsupported("--strip-all may not be used with --emit-relocs")) }
    let ready = relocs.prepare(resolution, layout, rules)?
    base_layout = ready.layout
    prepared = ready.tables
  }
  var pieces: List[List[Bytes]] = []
  for chunk in base_layout.chunks {
    var group: List[Bytes] = []
    if chunk.contents == null and chunk.kind != abi.SHT_NOBITS {
      for piece in chunk.pieces { group += [piece_contents(resolution, base_layout, piece)?] }
    }
    pieces += [group]
  }
  Ok(Relocated(layout: base_layout, pieces: pieces, tables: prepared))
}

## The chunks and program headers placed at their file offsets before the file header, the tables and the trailing
## padding. layout is the layout whose chunk offsets and compression sizes the section headers describe; content_end is
## where data after the contents starts.
export type Packed = {layout: plan.Layout, runs: List[Run], content_end: Int, tables: sections.Tables?, binary: Bool}

# The ordered-layout path: chunks and program headers are runs at their layout offsets, compressed chunks resize.
pure ordered_pack(relocated: Relocated, debug_file: Bool, compression: request.DebugCompression) -> Result[Packed, failure.LinkError] {
  let base_layout = relocated.layout
  var runs: List[Run] = []
  var chunks: List[plan.Chunk] = []
  var content_end = HEADER_SIZE
  for chunk_index, chunk in base_layout.chunks {
    if chunk.kind == abi.SHT_NOBITS {
      chunks += [chunk]
      continue
    }
    var data = if chunk.contents != null { literal_contents(chunk)? } else { joined_pieces(chunk, relocated.pieces[chunk_index])? }
    if compressed.eligible(compression, chunk.name, chunk.kind, chunk.flags, chunk.size) {
      let squeezed = compressed.encode(compression, data, chunk.align, chunk.flags)?
      if squeezed != null {
        data = squeezed ?? data
        chunks += [{...chunk, flags: compressed.compressed_flags(chunk.flags), align: 1, size: data.len()}]
        runs += [Run(offset: chunk.offset, data: data)]
        if chunk.offset + data.len() > content_end { content_end = chunk.offset + data.len() }
        continue
      }
    }
    chunks += [chunk]
    runs += [Run(offset: chunk.offset, data: data)]
    if chunk.offset + data.len() > content_end { content_end = chunk.offset + data.len() }
  }
  var program_data = b""
  if !debug_file and !base_layout.segments.is_empty() {
    var parts: List[Bytes] = []
    for segment in base_layout.segments { parts += [program_header(segment)?] }
    program_data = bytes.concat(parts)
    runs += [Run(offset: base_layout.phdr_offset, data: program_data)]
    if base_layout.phdr_offset + program_data.len() > content_end { content_end = base_layout.phdr_offset + program_data.len() }
  }
  Ok(Packed(layout: {...base_layout, chunks: chunks}, runs: runs, content_end: content_end, tables: relocated.tables, binary: false))
}

## Places the relocated chunks, compressed debug sections, inter-piece gaps and program headers into runs at their file
## offsets. body_start is the offset of the first output byte when it is not a binary.
export pure pack_image(resolution: plan.Resolution, relocated: Relocated, debug_file: Bool, compression: request.DebugCompression = request.DebugPlain, binary: Bool = false) -> Result[Packed, failure.LinkError] {
  let base_layout = relocated.layout
  if base_layout.ordered { return ordered_pack(relocated, debug_file, compression) }
  let segment_count = if debug_file or binary { 0 } else { base_layout.segments.len() }
  var runs: List[Run] = []
  if !debug_file and !binary and segment_count > 0 {
    var header_parts: List[Bytes] = []
    for segment in base_layout.segments { header_parts += [program_header(segment)?] }
    runs += [Run(offset: HEADER_SIZE, data: bytes.concat(header_parts))]
  }
  var cursor = if binary { 0 } else { HEADER_SIZE + PROGRAM_HEADER_SIZE * segment_count }
  var chunks: List[plan.Chunk] = []
  for chunk_index, chunk in base_layout.chunks {
    if chunk.kind == abi.SHT_NOBITS {
      chunks += [chunk]
      continue
    }
    var encoded = b""
    if compressed.eligible(compression, chunk.name, chunk.kind, chunk.flags, chunk.size) {
      let raw = if chunk.contents != null { literal_contents(chunk)? } else { joined_pieces(chunk, relocated.pieces[chunk_index])? }
      let squeezed = compressed.encode(compression, raw, chunk.align, chunk.flags)?
      if squeezed != null { encoded = squeezed ?? b"" }
    }
    if encoded.len() > 0 {
      let start = chunk_offset(chunk, cursor)
      if start < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
      runs += [Run(offset: start, data: encoded)]
      cursor = start + encoded.len()
      chunks += [{...chunk, offset: start, flags: compressed.compressed_flags(chunk.flags), align: 1, size: encoded.len()}]
      continue
    }
    if chunk.contents != null {
      let literal = literal_contents(chunk)?
      let start = chunk_offset(chunk, cursor)
      if start < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
      runs += [Run(offset: start, data: literal)]
      cursor = start + literal.len()
      chunks += [{...chunk, offset: start}]
      continue
    }
    let base = chunk_offset(chunk, cursor)
    if base < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
    chunks += [{...chunk, offset: base}]
    let piece_bytes = relocated.pieces[chunk_index]
    for piece_index, piece in chunk.pieces {
      let start = base + piece.offset
      if start > cursor { runs += [Run(offset: cursor, data: gap(base_layout, chunk_index, base, cursor, start)?)] }
      let contents = if piece_index < piece_bytes.len() { piece_bytes[piece_index] } else { b"" }
      runs += [Run(offset: start, data: contents)]
      cursor = start + contents.len()
    }
    let chunk_end = base + chunk.size
    if chunk_end > cursor {
      runs += [Run(offset: cursor, data: gap(base_layout, chunk_index, base, cursor, chunk_end)?)]
      cursor = chunk_end
    }
  }
  Ok(Packed(layout: {...base_layout, chunks: chunks}, runs: runs, content_end: cursor, tables: relocated.tables, binary: binary))
}

## Builds the whole output file from the packed runs: the symbol table, section headers, file header and the trailing
## padding, in offset order. entry is the address of the first instruction. strip leaves out .symtab and .strtab. pie
## makes the file ET_DYN, as a static or dynamic PIE and a shared library are. debug_file leaves out the program headers
## and writes symbols whose sections are not loaded with their offset in the section. rules shape the symbol table and
## whether a section header table is written; gdb_index appends an index section when given.
export pure serialize(resolution: plan.Resolution, packed: Packed, machine: request.Machine, entry: Int, strip: Bool, pie: Bool = false, debug_file: Bool = false, rules: symbols.Rules = symbols.Rules(), gdb_index: Bytes? = null) -> Result[Bytes, failure.LinkError] {
  let sized = packed.layout
  var tables: sections.Tables? = packed.tables
  if tables == null and !strip { tables = symbols.build(resolution, sized, debug_file, rules)? }
  var runs = packed.runs
  var trailer = b""
  if !packed.binary {
    let tail = sections.tail(sized, tables, packed.content_end, rules.headers, gdb_index)?
    trailer = tail.data
    tables = null
    let segment_count = if debug_file { 0 } else { sized.segments.len() }
    runs += [Run(offset: 0, data: file_header(machine, entry, segment_count, tail, pie, sized.phdr_offset)?)]
  }
  let sorted = runs |> sort-by { |item| item.offset }
  var cursor = 0
  for block in sorted {
    if block.offset < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: "output sections overlap")) }
    cursor = block.offset + block.data.len()
  }
  var total = cursor
  if !packed.binary {
    if cursor > packed.content_end { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {packed.content_end - cursor} bytes")) }
    total = packed.content_end + trailer.len()
  }
  var image = match bytes.zero(total) {
    Ok(blank) => blank
    Err(_) => { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {total} bytes")) }
  }
  for block in sorted { image = bytes.with_bytes(image, block.offset, block.data) ?? image }
  if !packed.binary { image = bytes.with_bytes(image, packed.content_end, trailer) ?? image }
  Ok(image)
}

## Builds the whole output file in one call: relocate, pack and serialize. entry is the address of the first instruction.
## strip leaves out .symtab and .strtab. pie makes the file ET_DYN, as a static or dynamic PIE and a shared library are.
## debug_file leaves out the program headers and writes symbols whose sections are not loaded with their offset in the
## section. compression squeezes .debug_* sections. rules shape the symbol table and whether a section header table is
## written; emit_relocs adds the `.rela` sections and the section symbols they name; gdb_index appends an index section
## when given.
export pure image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, strip: Bool, pie: Bool = false, debug_file: Bool = false, compression: request.DebugCompression = request.DebugPlain, rules: symbols.Rules = symbols.Rules(), gdb_index: Bytes? = null, emit_relocs: Bool = false, binary: Bool = false) -> Result[Bytes, failure.LinkError] {
  let relocated = relocate(resolution, layout, strip, rules, emit_relocs)?
  let packed = pack_image(resolution, relocated, debug_file, compression, binary)?
  serialize(resolution, packed, machine, entry, strip, pie, debug_file, rules, gdb_index)
}
