##! Serializes a finished layout into the output file's bytes.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.contracts.request
use src.emit.compressed
use src.emit.late
use src.emit.pack
use src.emit.sections
use src.emit.symbols
use src.reloc.apply

const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const ET_EXEC = 2
const ET_DYN = 3

pure file_header(machine: request.Machine, entry: Int, segment_count: Int, tail: sections.Tail, pie: Bool) -> Result[Bytes, failure.LinkError] {
  let code = match machine {
    request.Amd64 => 62
    request.Arm64 => 183
  }
  let file_type = if pie { ET_DYN } else { ET_EXEC }
  Ok(bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    pack.field(file_type, 2)?, pack.field(code, 2)?, pack.field(1, 4)?, pack.field(entry, 8)?, pack.field(HEADER_SIZE, 8)?, pack.field(tail.table_offset, 8)?, pack.field(0, 4)?,
    pack.field(HEADER_SIZE, 2)?, pack.field(PROGRAM_HEADER_SIZE, 2)?, pack.field(segment_count, 2)?, pack.field(64, 2)?, pack.field(tail.count, 2)?, pack.field(tail.names_index, 2)?,
  ]))
}

pure program_header(segment: plan.Segment) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(segment.kind, 4)?, pack.field(segment.flags, 4)?, pack.field(segment.offset, 8)?, pack.field(segment.address, 8)?, pack.field(segment.address, 8)?,
    pack.field(segment.file_size, 8)?, pack.field(segment.memory_size, 8)?, pack.field(segment.align, 8)?,
  ]))
}

pure chunk_contents(resolution: plan.Resolution, layout: plan.Layout, chunk: plan.Chunk) -> Result[Bytes, failure.LinkError] {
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

## Builds the whole output file. entry is the address of the first instruction. strip leaves out .symtab and .strtab.
## pie makes the file ET_DYN, as a static or dynamic PIE and a shared library are. compression squeezes .debug_* sections.
export pure image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, strip: Bool, pie: Bool = false, compression: request.DebugCompression = request.DebugPlain) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  for segment in layout.segments { parts += [program_header(segment)?] }
  var cursor = HEADER_SIZE + PROGRAM_HEADER_SIZE * layout.segments.len()
  var chunks: List[plan.Chunk] = []
  for chunk in layout.chunks {
    if chunk.kind == abi.SHT_NOBITS {
      chunks += [chunk]
      continue
    }
    var packed = b""
    if compressed.eligible(compression, chunk.name, chunk.kind, chunk.flags, chunk.size) {
      let raw = chunk_contents(resolution, layout, chunk)?
      let squeezed = compressed.encode(compression, raw, chunk.align, chunk.flags)?
      if squeezed != null { packed = squeezed }
    }
    if packed.len() > 0 {
      if chunk.offset > cursor { parts += [pack.padding(chunk.offset - cursor)?] }
      parts += [packed]
      cursor = chunk.offset + packed.len()
      chunks += [{...chunk, flags: compressed.compressed_flags(chunk.flags), align: 1, size: packed.len()}]
      continue
    }
    chunks += [chunk]
    for piece in chunk.pieces {
      let section = resolution.objects[piece.object].sections[piece.section]
      let start = chunk.offset + piece.offset
      if start > cursor { parts += [pack.padding(start - cursor)?] }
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
      cursor = start + contents.len()
    }
  }
  let sized = {...layout, chunks: chunks}
  var tables: sections.Tables? = null
  if !strip { tables = symbols.build(resolution, sized)? }
  let tail = sections.tail(sized, tables, cursor)?
  Ok(bytes.concat([file_header(machine, entry, layout.segments.len(), tail, pie)?] + parts + [tail.data]))
}
