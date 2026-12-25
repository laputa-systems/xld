##! Serializes a finished layout into the output file's bytes.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.contracts.request
use src.reloc.apply

const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56

pure field(value: Int, width: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.pack_le(value, width) {
    Ok(packed) => Ok(packed)
    Err(_) => Err(failure.LinkError.Limit(limit: "field", message: f"{value} does not fit in {width} bytes"))
  }
}

pure padding(count: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(count) {
    Ok(zeros) => Ok(zeros)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {count} bytes"))
  }
}

pure file_header(machine: request.Machine, entry: Int, segment_count: Int) -> Result[Bytes, failure.LinkError] {
  let code = match machine {
    request.Amd64 => 62
    request.Arm64 => 183
  }
  Ok(bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    field(2, 2)?, field(code, 2)?, field(1, 4)?, field(entry, 8)?, field(HEADER_SIZE, 8)?, field(0, 8)?, field(0, 4)?,
    field(HEADER_SIZE, 2)?, field(PROGRAM_HEADER_SIZE, 2)?, field(segment_count, 2)?, field(64, 2)?, field(0, 2)?, field(0, 2)?,
  ]))
}

pure program_header(segment: plan.Segment) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    field(segment.kind, 4)?, field(segment.flags, 4)?, field(segment.offset, 8)?, field(segment.address, 8)?, field(segment.address, 8)?,
    field(segment.file_size, 8)?, field(segment.memory_size, 8)?, field(segment.align, 8)?,
  ]))
}

## Builds the whole output file. entry is the address of the first instruction.
export pure image(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, entry: Int) -> Result[Bytes, failure.LinkError] {
  var parts = [file_header(machine, entry, layout.segments.len())?]
  for segment in layout.segments { parts += [program_header(segment)?] }
  var cursor = HEADER_SIZE + PROGRAM_HEADER_SIZE * layout.segments.len()
  for chunk in layout.chunks {
    if chunk.kind == abi.SHT_NOBITS { continue }
    for piece in chunk.pieces {
      let section = resolution.objects[piece.object].sections[piece.section]
      let start = chunk.offset + piece.offset
      if start > cursor { parts += [padding(start - cursor)?] }
      let contents = if section.kind == abi.SHT_NOBITS { padding(section.size)? } else { apply.relocated(resolution, layout, piece.object, piece.section)? }
      parts += [contents]
      cursor = start + contents.len()
    }
  }
  Ok(bytes.concat(parts))
}
