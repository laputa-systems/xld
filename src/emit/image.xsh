##! Serializes a finished layout into the output file's bytes.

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

pure chunk_contents(resolution: plan.Resolution, layout: plan.Layout, chunk: plan.Chunk) -> Result[Bytes, failure.LinkError] {
  if chunk.contents != null {
    let literal = chunk.contents ?? b""
    if literal.len() != chunk.size { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} has {literal.len()} bytes where its size is {chunk.size}")) }
    return Ok(literal)
  }
  var parts: List[Bytes] = []
  var cursor = 0
  for piece in chunk.pieces {
    if piece.offset > cursor { parts += [pack.padding(piece.offset - cursor)?] }
    let section = resolution.objects[piece.object].sections[piece.section]
    let computed = late.contents(resolution, layout, piece)?
    var contents = pack.padding(0)?
    if computed != null {
      contents = computed
    } else if section.kind == abi.SHT_NOBITS {
      contents = pack.padding(section.size)?
    } else {
      contents = apply.relocated(resolution, layout, piece.object, piece.section)?
    }
    parts += [contents]
    cursor = piece.offset + contents.len()
  }
  if chunk.size > cursor { parts += [pack.padding(chunk.size - cursor)?] }
  Ok(bytes.concat(parts))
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

type Run = {offset: Int, data: Bytes}

pure ordered_image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, strip: Bool, pie: Bool, debug_file: Bool, compression: request.DebugCompression, rules: symbols.Rules, gdb_index: Bytes?, prepared: sections.Tables?) -> Result[Bytes, failure.LinkError] {
  var runs: List[Run] = []
  var chunks: List[plan.Chunk] = []
  var content_end = HEADER_SIZE
  for chunk in layout.chunks {
    if chunk.kind == abi.SHT_NOBITS {
      chunks += [chunk]
      continue
    }
    var data = chunk_contents(resolution, layout, chunk)?
    if chunk.contents == null and compressed.eligible(compression, chunk.name, chunk.kind, chunk.flags, chunk.size) {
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
  if !debug_file and !layout.segments.is_empty() {
    var parts: List[Bytes] = []
    for segment in layout.segments { parts += [program_header(segment)?] }
    program_data = bytes.concat(parts)
    runs += [Run(offset: layout.phdr_offset, data: program_data)]
    if layout.phdr_offset + program_data.len() > content_end { content_end = layout.phdr_offset + program_data.len() }
  }
  let sized = {...layout, chunks: chunks}
  var tables: sections.Tables? = prepared
  if tables == null and !strip { tables = symbols.build(resolution, sized, debug_file, rules)? }
  let tail = sections.tail(sized, tables, content_end, rules.headers, gdb_index)?
  runs += [Run(offset: 0, data: file_header(machine, entry, if debug_file { 0 } else { layout.segments.len() }, tail, pie, layout.phdr_offset)?)]
  let sorted = runs |> sort-by { |item| item.offset }
  var parts: List[Bytes] = []
  var cursor = 0
  for block in sorted {
    if block.offset < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: "output sections overlap")) }
    if block.offset > cursor { parts += [pack.padding(block.offset - cursor)?] }
    parts += [block.data]
    cursor = block.offset + block.data.len()
  }
  parts += [pack.padding(content_end - cursor)?]
  parts += [tail.data]
  Ok(bytes.concat(parts))
}

## Builds the whole output file. entry is the address of the first instruction. strip leaves out .symtab and .strtab.
## pie makes the file ET_DYN, as a static or dynamic PIE and a shared library are. debug_file leaves out the program
## headers and writes symbols whose sections are not loaded with their offset in the section. compression squeezes
## .debug_* sections. rules shape the symbol table and whether a section header table is written; emit_relocs adds the
## `.rela` sections and the section symbols they name; gdb_index appends an index section when given.
export pure image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, strip: Bool, pie: Bool = false, debug_file: Bool = false, compression: request.DebugCompression = request.DebugPlain, rules: symbols.Rules = symbols.Rules(), gdb_index: Bytes? = null, emit_relocs: Bool = false, binary: Bool = false) -> Result[Bytes, failure.LinkError] {
  var base_layout = layout
  var prepared: sections.Tables? = null
  if emit_relocs {
    if strip { return Err(failure.unsupported("--strip-all may not be used with --emit-relocs")) }
    let ready = relocs.prepare(resolution, layout, rules)?
    base_layout = ready.layout
    prepared = ready.tables
  }
  if base_layout.ordered {
    return ordered_image(resolution, base_layout, machine, entry, strip, pie, debug_file, compression, rules, gdb_index, prepared)
  }
  var parts: List[Bytes] = []
  let segment_count = if debug_file or binary { 0 } else { base_layout.segments.len() }
  if !debug_file and !binary {
    for segment in layout.segments { parts += [program_header(segment)?] }
  }
  var cursor = if binary { 0 } else { HEADER_SIZE + PROGRAM_HEADER_SIZE * segment_count }
  var chunks: List[plan.Chunk] = []
  for chunk_index, chunk in base_layout.chunks {
    if chunk.kind == abi.SHT_NOBITS {
      chunks += [chunk]
      continue
    }
    var packed = b""
    if compressed.eligible(compression, chunk.name, chunk.kind, chunk.flags, chunk.size) {
      let raw = chunk_contents(resolution, base_layout, chunk)?
      let squeezed = compressed.encode(compression, raw, chunk.align, chunk.flags)?
      if squeezed != null { packed = squeezed }
    }
    if packed.len() > 0 {
      let start = chunk_offset(chunk, cursor)
      if start < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
      if start > cursor { parts += [pack.padding(start - cursor)?] }
      parts += [packed]
      cursor = start + packed.len()
      chunks += [{...chunk, offset: start, flags: compressed.compressed_flags(chunk.flags), align: 1, size: packed.len()}]
      continue
    }
    if chunk.contents != null {
      let literal = chunk.contents ?? b""
      if literal.len() != chunk.size { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} has {literal.len()} bytes where its size is {chunk.size}")) }
      let start = chunk_offset(chunk, cursor)
      if start < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
      if start > cursor { parts += [pack.padding(start - cursor)?] }
      parts += [literal]
      cursor = start + literal.len()
      chunks += [{...chunk, offset: start}]
      continue
    }
    let base = chunk_offset(chunk, cursor)
    if base < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
    chunks += [{...chunk, offset: base}]
    for piece in chunk.pieces {
      let section = resolution.objects[piece.object].sections[piece.section]
      let start = base + piece.offset
      if start > cursor { parts += [gap(base_layout, chunk_index, base, cursor, start)?] }
      let computed = late.contents(resolution, base_layout, piece)?
      var contents = pack.padding(0)?
      if computed != null {
        contents = computed
      } else if section.kind == abi.SHT_NOBITS {
        contents = pack.padding(section.size)?
      } else {
        contents = apply.relocated(resolution, base_layout, piece.object, piece.section)?
      }
      parts += [contents]
      cursor = start + contents.len()
    }
    let chunk_end = base + chunk.size
    if chunk_end > cursor {
      parts += [gap(base_layout, chunk_index, base, cursor, chunk_end)?]
      cursor = chunk_end
    }
  }
  if binary { return Ok(bytes.concat(parts)) }
  let sized = {...base_layout, chunks: chunks}
  var tables: sections.Tables? = prepared
  if tables == null and !strip { tables = symbols.build(resolution, sized, debug_file, rules)? }
  let tail = sections.tail(sized, tables, cursor, rules.headers, gdb_index)?
  Ok(bytes.concat([file_header(machine, entry, segment_count, tail, pie)?] + parts + [tail.data]))
}
