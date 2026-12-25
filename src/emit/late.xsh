##! Section contents that depend on the final layout, computed when the image is written.
##!
##! Today that is .eh_frame_hdr: the pointer to .eh_frame, the number of FDEs, and the (function, FDE) pairs sorted by
##! function, all relative to the table, as the donor writes them.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.elf.fields
use src.emit.pack
use src.layout.arrange
use src.linker.ehframe
use src.resolve.symbols

const LINKER = "<linker>"
const INT32_MIN = -2147483648
const INT32_MAX = 2147483647
# The donor's entry for an FDE that covers no addresses: it sorts last and names no FDE.
const EMPTY_FUNCTION = 2147483647
const MOST_PAIRS = 1073741824

type Pair = {key: Int, function: Int, fde: Int}

pure signed32(value: Int) -> Result[Bytes, failure.LinkError] {
  if value < INT32_MIN or value > INT32_MAX { return Err(failure.LinkError.Overflow(input: LINKER, section: ehframe.HEADER_NAME, offset: 0, message: f"address out of range of {ehframe.HEADER_NAME}")) }
  pack.field(value.word_and(4294967295), 4)
}

pure placed(layout: plan.Layout, index: Int, section: Int) -> Result[Int, failure.LinkError] {
  let address = layout.addresses[index][section]
  if address == null { return Err(failure.malformed(LINKER, "a table of frame records refers to a section that is not loaded")) }
  Ok(address)
}

pure table(resolution: plan.Resolution, layout: plan.Layout, owner: Int, header: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[owner]
  var frame_index = -1
  for index, section in unit.sections {
    if section.name == ehframe.SECTION_NAME and section.kind != abi.SHT_NULL { frame_index = index }
  }
  if frame_index < 0 { return Err(failure.malformed(LINKER, f"{ehframe.HEADER_NAME} without {ehframe.SECTION_NAME}")) }
  let section = unit.sections[frame_index]
  let origin = placed(layout, owner, header)?
  let frame_address = placed(layout, owner, frame_index)?
  var first: Map[Int] = {}
  for index, entry in unit.relocations[frame_index] { first[f"{entry.offset}"] = index }
  var pairs: List[Pair] = []
  for frame in ehframe.frames(LINKER, section.data)? {
    if frame.is_cie { continue }
    # The function is the first relocation's target, at offset 8 of the record.
    let found = first.get(f"{frame.offset + 8}") ?? -1
    if found < 0 { return Err(failure.malformed(LINKER, "an FDE has no relocation for its function")) }
    let entry = unit.relocations[frame_index][found]
    let site = symbols.definition(resolution, owner, entry.symbol)?
    let start = (if site == null { 0 } else { arrange.symbol_address(resolution, layout, site)? }) + entry.addend
    let range_at = frame.offset + 8 + frame.pointer_size
    let range = if frame.pointer_size == 4 { fields.u32(LINKER, section.data, range_at)? } else { fields.u64(LINKER, section.data, range_at)? }
    let place = pairs.len()
    if place >= MOST_PAIRS { return Err(failure.LinkError.Limit(limit: "fdes", message: "too many frame descriptions")) }
    if range == 0 {
      pairs += [Pair(key: (EMPTY_FUNCTION - INT32_MIN) * MOST_PAIRS + place, function: EMPTY_FUNCTION, fde: 0)]
    } else {
      let function = start - origin
      if function < INT32_MIN or function > INT32_MAX { return Err(failure.LinkError.Overflow(input: LINKER, section: ehframe.HEADER_NAME, offset: 0, message: f"address out of range of {ehframe.HEADER_NAME}")) }
      pairs += [Pair(key: (function - INT32_MIN) * MOST_PAIRS + place, function: function, fde: frame_address + frame.offset - origin)]
    }
  }
  var parts = [b"\x01\x1b\x03\x3b", signed32(frame_address - origin - 4)?, pack.field(pairs.len(), 4)?]
  for pair in pairs |> sort-by .key {
    parts += [signed32(pair.function)?, signed32(pair.fde)?]
  }
  let contents = bytes.concat(parts)
  if contents.len() != unit.sections[header].size {
    return Err(failure.malformed(LINKER, f"{ehframe.HEADER_NAME} was sized for another number of frame descriptions"))
  }
  Ok(contents)
}

## The contents of an input section whose bytes only the layout decides, or null for any other section.
export pure contents(resolution: plan.Resolution, layout: plan.Layout, piece: plan.Piece) -> Result[Bytes?, failure.LinkError] {
  let owner = resolution.objects.len() - 1
  if piece.object != owner or resolution.objects[owner].name != LINKER { return Ok(null) }
  if resolution.objects[owner].sections[piece.section].name != ehframe.HEADER_NAME { return Ok(null) }
  Ok(table(resolution, layout, owner, piece.section)?)
}
