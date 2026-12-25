##! Assigns addresses and file offsets when --section-start moves sections, and groups the resulting ranges into
##! segments. Donor: set_virtual_addresses_regular, set_file_offsets and create_phdr in mold elf/passes.rs and
##! elf/chunks/mod.rs.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.notes
use src.layout.placed_thunks
use src.layout.placement
use src.layout.segments as segs
use src.linker.ehframe
use src.linker.property

const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const NOT_LOADED = 4

pure is_tls(flags: Int) -> Bool {
  flags.word_and(abi.SHF_TLS) != 0
}

pure is_tbss(chunk: plan.Chunk) -> Bool {
  chunk.kind == abi.SHT_NOBITS and is_tls(chunk.flags)
}

pure align_of(value: Int) -> Int {
  if value < 1 { 1 } else { value }
}

pure template_segment(chunks: List[plan.Chunk]) -> plan.Segment? {
  let members = [chunk for chunk in chunks if is_tls(chunk.flags)]
  if members.is_empty() { return null }
  let first = members[0]
  var end = first.address
  var contents = 0
  var align = 1
  for chunk in members {
    if chunk.address + chunk.size > end { end = chunk.address + chunk.size }
    if !is_tbss(chunk) { contents = chunk.address + chunk.size - first.address }
    if chunk.align > align { align = chunk.align }
  }
  plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: first.offset, address: first.address, file_size: contents, memory_size: end - first.address, align: align)
}

pure segment_named(chunks: List[plan.Chunk], name: Str) -> plan.Chunk? {
  for chunk in chunks {
    if chunk.name == name { return chunk }
  }
  null
}

pure other_segments(chunks: List[plan.Chunk], policy: segs.Policy) -> List[plan.Segment] {
  let page = policy.page
  var segments: List[plan.Segment] = []
  if let interp = segment_named(chunks, ".interp") {
    segments += [plan.Segment(kind: abi.PT_INTERP, flags: abi.PF_R, offset: interp.offset, address: interp.address, file_size: interp.size, memory_size: interp.size, align: align_of(interp.align))]
  }
  segments += notes.segments(chunks, segs.note_flags(policy))
  var items: List[placement.LoadItem] = []
  let headers = segment_named(chunks, "EHDR")
  if headers != null {
    let top = headers ?? plan.Chunk(name: "", kind: 0, flags: 0, align: 1, address: 0, offset: 0, size: 0, pieces: [])
    items += [placement.LoadItem(name: "EHDR", kind: abi.SHT_PROGBITS, address: top.address, offset: top.offset, size: top.size, align: top.align, flags: segs.header_flags(policy))]
  }
  for chunk in chunks {
    if chunk.name == "EHDR" { continue }
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or is_tbss(chunk) { continue }
    items += [placement.LoadItem(name: chunk.name, kind: chunk.kind, address: chunk.address, offset: chunk.offset, size: chunk.size, align: chunk.align, flags: segs.flags(chunk, policy))]
  }
  let sorted = items |> sort-by { |item| item.address }
  segments += placement.load_segments(sorted, page)
  if let dynamic = segment_named(chunks, ".dynamic") {
    if dynamic.flags.word_and(abi.SHF_ALLOC) != 0 and dynamic.size != 0 {
      segments += [plan.Segment(kind: abi.PT_DYNAMIC, flags: segs.flags(dynamic, policy), offset: dynamic.offset, address: dynamic.address, file_size: dynamic.size, memory_size: dynamic.size, align: 8)]
    }
  }
  if let template = template_segment(chunks) {
    segments += [template ?? plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 1)]
  }
  if let frame = segment_named(chunks, ehframe.HEADER_NAME) {
    segments += [plan.Segment(kind: abi.PT_GNU_EH_FRAME, flags: abi.PF_R, offset: frame.offset, address: frame.address, file_size: frame.size, memory_size: frame.size, align: 4)]
  }
  if let note = segment_named(chunks, property.SECTION) {
    segments += [plan.Segment(kind: abi.PT_GNU_PROPERTY, flags: abi.PF_R, offset: note.offset, address: note.address, file_size: note.size, memory_size: note.size, align: align_of(note.align))]
  }
  segments += [segs.stack(policy)]
  segments += segs.spares(policy)
  segments
}

pure placed_once(resolution: plan.Resolution, chunks: List[plan.Chunk], machine: request.Machine, limits: request.Limits, kind: request.OutputKind, base: Int, prepared: placement.Prepared, policy: segs.Policy, guess: Int) -> Result[plan.Layout, failure.LinkError] {
  let page = policy.page
  let headers_size = HEADER_SIZE + PROGRAM_HEADER_SIZE * guess
  var placed = chunks
  var tls_align = 1
  for chunk in placed {
    if is_tls(chunk.flags) and chunk.align > tls_align { tls_align = chunk.align }
  }
  var addr = base + headers_size
  var previous_flags = segs.header_flags(policy)
  var previous_tls = false
  var index = 0
  while index < placed.len() {
    let chunk = placed[index]
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 { index += 1; continue }
    let flags = segs.flags(chunk, policy)
    match prepared.section_start.get(chunk.name) {
      Ok(start) => {
        addr = start
        placed[index].address = addr
        addr += chunk.size
        previous_flags = flags
        previous_tls = is_tls(chunk.flags)
        index += 1
        continue
      }
      Err(_) => ()
    }
    if flags != previous_flags {
      addr = segs.advance(previous_flags, flags, addr, 0, policy).address
    }
    if is_tls(chunk.flags) and !previous_tls { addr = placement.rounded(addr, tls_align) }
    if is_tbss(chunk) {
      var next = addr
      var cursor = index
      while cursor < placed.len() and placed[cursor].flags.word_and(abi.SHF_ALLOC) != 0 and is_tbss(placed[cursor]) {
        let item = placed[cursor]
        next = placement.rounded(next, align_of(item.align))
        placed[cursor].address = next
        next += item.size
        cursor += 1
      }
      let last = placed[cursor - 1]
      previous_flags = segs.flags(last, policy)
      previous_tls = true
      index = cursor
      continue
    }
    addr = placement.rounded(addr, align_of(chunk.align))
    placed[index].address = addr
    addr += chunk.size
    previous_flags = flags
    previous_tls = is_tls(chunk.flags)
    index += 1
  }
  var offset = headers_size
  for position in range(placed.len()) {
    let chunk = placed[position]
    if chunk.kind == abi.SHT_NOBITS {
      placed[position].offset = offset
      continue
    }
    if chunk.flags.word_and(abi.SHF_ALLOC) != 0 {
      let align = if chunk.align > page { chunk.align } else { page }
      offset = placement.align_with_skew(offset, align, chunk.address)
    } else {
      offset = placement.rounded(offset, align_of(chunk.align))
    }
    placed[position].offset = offset
    offset += chunk.size
    if offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
  }
  var addresses: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var positions: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  for chunk in placed {
    for piece in chunk.pieces {
      if chunk.flags.word_and(abi.SHF_ALLOC) != 0 { addresses[piece.object][piece.section] = chunk.address + piece.offset } else { positions[piece.object][piece.section] = piece.offset }
    }
  }
  var with_header = [plan.Chunk(name: "EHDR", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 8, address: base, offset: 0, size: headers_size, pieces: [])] + placed
  let others = other_segments(with_header, policy)
  let total = others.len() + 1
  let phdr = plan.Segment(kind: abi.PT_PHDR, flags: abi.PF_R, offset: HEADER_SIZE, address: base + HEADER_SIZE, file_size: PROGRAM_HEADER_SIZE * total, memory_size: PROGRAM_HEADER_SIZE * total, align: 8)
  let segments = [phdr] + others
  Ok(plan.Layout(chunks: placed, segments: segments, addresses: addresses, file_size: offset, positions: positions, ordered: false, ehdr_address: base, phdr_address: base + HEADER_SIZE, phdr_offset: HEADER_SIZE, ehdr_alloc: true, phdr_alloc: true))
}

## Lays out chunks with --section-start. The program header count affects the headers' size, and thunk groups change
## output section sizes, so the layout repeats until both agree with the result it produced.
export pure layout(resolution: plan.Resolution, chunks: List[plan.Chunk], machine: request.Machine, limits: request.Limits, kind: request.OutputKind, base: Int, prepared: placement.Prepared, policy: segs.Policy) -> Result[plan.Layout, failure.LinkError] {
  var guess = 1
  var result = placed_once(resolution, chunks, machine, limits, kind, base, prepared, policy, guess)?
  var current = result.chunks
  for _ in range(24) {
    if result.segments.len() != guess {
      guess = result.segments.len()
      result = placed_once(resolution, current, machine, limits, kind, base, prepared, policy, guess)?
      continue
    }
    let planned = placed_thunks.adjust(result, resolution, machine)?
    if !planned.changed {
      placement.check_overlaps(result.chunks)?
      let thunks = placed_thunks.finish(planned.entries, result.chunks)?
      return Ok({...result, thunks: thunks})
    }
    current = planned.chunks
    guess = result.segments.len()
    result = placed_once(resolution, current, machine, limits, kind, base, prepared, policy, guess)?
  }
  Err(failure.malformed("thunk layout", "--section-start thunk placement did not converge"))
}
