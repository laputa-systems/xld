##! Serializes a finished layout into the output file's bytes.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.contracts.request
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
  let table = if segment_count == 0 { 0 } else { HEADER_SIZE }
  Ok(bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    pack.field(file_type, 2)?, pack.field(code, 2)?, pack.field(1, 4)?, pack.field(entry, 8)?, pack.field(table, 8)?, pack.field(tail.table_offset, 8)?, pack.field(0, 4)?,
    pack.field(HEADER_SIZE, 2)?, pack.field(PROGRAM_HEADER_SIZE, 2)?, pack.field(segment_count, 2)?, pack.field(64, 2)?, pack.field(tail.count, 2)?, pack.field(tail.names_index, 2)?,
  ]))
}

pure program_header(segment: plan.Segment) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(segment.kind, 4)?, pack.field(segment.flags, 4)?, pack.field(segment.offset, 8)?, pack.field(segment.address, 8)?, pack.field(segment.address, 8)?,
    pack.field(segment.file_size, 8)?, pack.field(segment.memory_size, 8)?, pack.field(segment.align, 8)?,
  ]))
}

## Builds the whole output file. entry is the address of the first instruction. strip leaves out .symtab and .strtab.
## pie makes the file ET_DYN, as a static or dynamic PIE and a shared library are. debug_file leaves out the program
## headers and writes symbols whose sections are not loaded with their offset in the section.
export pure image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int, strip: Bool, pie: Bool = false, debug_file: Bool = false) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  let segment_count = if debug_file { 0 } else { layout.segments.len() }
  if !debug_file {
    for segment in layout.segments { parts += [program_header(segment)?] }
  }
  var cursor = HEADER_SIZE + PROGRAM_HEADER_SIZE * segment_count
  for chunk in layout.chunks {
    if chunk.kind == abi.SHT_NOBITS { continue }
    if chunk.contents != null {
      let literal = chunk.contents ?? b""
      if literal.len() != chunk.size { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} has {literal.len()} bytes where its size is {chunk.size}")) }
      let start = chunk.offset
      if start < cursor { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"{chunk.name} overlaps earlier output")) }
      if start > cursor { parts += [pack.padding(start - cursor)?] }
      parts += [literal]
      cursor = start + literal.len()
      continue
    }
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
  var tables: sections.Tables? = null
  if !strip { tables = symbols.build(resolution, layout, debug_file)? }
  let tail = sections.tail(layout, tables, cursor)?
  Ok(bytes.concat([file_header(machine, entry, segment_count, tail, pie)?] + parts + [tail.data]))
}
