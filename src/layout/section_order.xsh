##! Lays out output sections in --section-order order, with explicit addresses, alignments and order symbols.
##! Donor: sort_output_sections_by_order and set_virtual_addresses_by_order in mold elf/passes.rs.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.notes
use src.layout.placement
use src.linker.ehframe
use src.linker.property

const PROGRAM_HEADER_SIZE = 56
const NOT_ALLOC_RANK = 1000000000

type Ranked = {index: Int, rank: Int}
type AllocItem = {kind: Int, placed: Int, rank: Int}
type FileItem = {kind: Int, placed: Int, rank: Int, address: Int, offset: Int, size: Int, align: Int, flags: Int, alloc: Bool, nobits: Bool}

pure align_of(value: Int) -> Int {
  if value < 1 { 1 } else { value }
}

pure is_tbss(chunk: plan.Chunk) -> Bool {
  chunk.kind == abi.SHT_NOBITS and chunk.flags.word_and(abi.SHF_TLS) != 0
}

pure group_name(chunk: plan.Chunk) -> Str {
  if chunk.kind == abi.SHT_NOBITS { return "BSS" }
  if chunk.flags.word_and(abi.SHF_EXECINSTR) != 0 { return "TEXT" }
  if chunk.flags.word_and(abi.SHF_WRITE) != 0 { return "DATA" }
  "RODATA"
}

pure rank_of(chunk: plan.Chunk, orders: List[request.SectionOrder]) -> Int? {
  for index, order in orders {
    match order {
      request.OrderSection(name) => if name == chunk.name { return index }
      else => ()
    }
  }
  let group = group_name(chunk)
  for index, order in orders {
    match order {
      request.OrderGroup(name) => if name.lower() == group.lower() { return index }
      else => ()
    }
  }
  null
}

pure token_index(orders: List[request.SectionOrder], wanted: Str) -> Int? {
  for index, order in orders {
    match order {
      request.OrderSection(name) => if name == wanted { return index }
      else => ()
    }
  }
  null
}

pure effective_split(prepared: placement.Prepared) -> request.PageSplit {
  if prepared.z_separate_code == request.PagesOverlap { request.PagesSplitAll } else { prepared.z_separate_code }
}

pure template_segment(chunks: List[plan.Chunk]) -> plan.Segment? {
  let members = [chunk for chunk in chunks if chunk.flags.word_and(abi.SHF_TLS) != 0]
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

# One attempt with a given program-header count: token placement, file offsets and the segments they produce.
pure attempt(resolution: plan.Resolution, chunks: List[plan.Chunk], machine: request.Machine, limits: request.Limits, kind: request.OutputKind, base: Int, prepared: placement.Prepared, guess: Int) -> Result[plan.Layout, failure.LinkError] {
  let page = placement.page_for(machine)
  let pie = kind != request.Static and kind != request.Relocatable
  let orders = prepared.section_order
  let ehdr_rank = token_index(orders, "EHDR")
  let phdr_rank = token_index(orders, "PHDR")
  let ehdr_listed = ehdr_rank != null
  let phdr_listed = phdr_rank != null
  let phdr_size = PROGRAM_HEADER_SIZE * guess

  var ranks: List[Int] = []
  for chunk in chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 { ranks += [NOT_ALLOC_RANK] } else {
      let rank = rank_of(chunk, orders)
      if rank == null { return Err(failure.LinkError.Usage(message: f"--section-order: missing section specification for {chunk.name}")) }
      ranks += [rank ?? 0]
    }
  }
  var ranked: List[Ranked] = []
  for index in range(chunks.len()) { ranked += [Ranked(index: index, rank: ranks[index])] }
  let sorted_ranks = ranked |> sort-by { |item| item.rank }
  var placed: List[plan.Chunk] = [chunks[item.index] for item in sorted_ranks]
  let placed_ranks = [ranks[item.index] for item in sorted_ranks]

  var alloc_items: List[AllocItem] = []
  if ehdr_listed { alloc_items += [AllocItem(kind: 0, placed: -1, rank: ehdr_rank ?? 0)] }
  if phdr_listed { alloc_items += [AllocItem(kind: 1, placed: -1, rank: phdr_rank ?? 0)] }
  for index in range(placed.len()) {
    if placed[index].flags.word_and(abi.SHF_ALLOC) != 0 { alloc_items += [AllocItem(kind: 2, placed: index, rank: placed_ranks[index])] }
  }
  let sorted_alloc = alloc_items |> sort-by { |item| item.rank }

  var addr = base
  var ehdr_address = 0
  var phdr_address = 0
  var previous_flags = 0
  var has_previous = false
  var order_addresses: Map[Int] = {}
  var item_position = 0
  for token_index_pos in range(orders.len()) {
    let token = orders[token_index_pos]
    match token {
      request.OrderAddress(value) => {
        if addr != base and value < addr {
          return Err(failure.LinkError.Usage(message: f"--section-order: address goes backward: requested {placement.hex(value)} < current {placement.hex(addr)} (at token '={placement.hex(value)}')"))
        }
        addr = value
      }
      request.OrderAlign(value) => if value > 1 { addr = placement.rounded(addr, value) }
      request.OrderSymbol(name) => order_addresses[name] = addr
      else => ()
    }
    if token is request.OrderSection(_) or token is request.OrderGroup(_) {
      while item_position < sorted_alloc.len() and sorted_alloc[item_position].rank == token_index_pos {
        let item = sorted_alloc[item_position]
        item_position += 1
        var flags = abi.PF_R
        var align = 8
        var size = 0
        if item.kind == 0 {
          size = 64
        } else if item.kind == 1 {
          size = phdr_size
        } else {
          let chunk = placed[item.placed]
          flags = placement.permission_flags(chunk.flags)
          align = align_of(chunk.align)
          size = chunk.size
        }
        if has_previous and flags != previous_flags {
          match effective_split(prepared) {
            request.PagesSplitAll => addr = placement.rounded(addr, page)
            request.PagesSplitCode => if previous_flags.word_and(abi.PF_X) != flags.word_and(abi.PF_X) { addr = placement.rounded(addr, page) }
            else => ()
          }
        }
        addr = placement.rounded(addr, align)
        if item.kind == 0 { ehdr_address = addr } else if item.kind == 1 { phdr_address = addr } else { placed[item.placed].address = addr }
        addr += size
        previous_flags = flags
        has_previous = true
      }
    }
  }

  var file_items: List[FileItem] = [
    FileItem(kind: 0, placed: -1, rank: if ehdr_listed { ehdr_rank ?? 0 } else { -2 }, address: ehdr_address, offset: 0, size: 64, align: 8, flags: abi.PF_R, alloc: ehdr_listed, nobits: false),
    FileItem(kind: 1, placed: -1, rank: if phdr_listed { phdr_rank ?? 0 } else { -1 }, address: phdr_address, offset: 0, size: phdr_size, align: 8, flags: abi.PF_R, alloc: phdr_listed, nobits: false),
  ]
  for index in range(placed.len()) {
    let chunk = placed[index]
    let alloc = chunk.flags.word_and(abi.SHF_ALLOC) != 0
    file_items += [FileItem(
      kind: 2, placed: index, rank: if alloc { placed_ranks[index] } else { NOT_ALLOC_RANK },
      address: if alloc { chunk.address } else { 0 }, offset: 0, size: chunk.size, align: align_of(chunk.align),
      flags: placement.permission_flags(chunk.flags), alloc: alloc, nobits: chunk.kind == abi.SHT_NOBITS,
    )]
  }
  let sorted_files = file_items |> sort-by { |item| item.rank }
  var file_offset = 0
  var placed_files = sorted_files
  for index in range(placed_files.len()) {
    let item = placed_files[index]
    if item.nobits {
      placed_files[index].offset = file_offset
      continue
    }
    if item.alloc {
      let align = if item.align > page { item.align } else { page }
      file_offset = placement.align_with_skew(file_offset, align, item.address)
    } else {
      file_offset = placement.rounded(file_offset, item.align)
    }
    placed_files[index].offset = file_offset
    file_offset += item.size
    if file_offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
  }
  var ehdr_offset = 0
  var phdr_offset = 0
  for item in placed_files {
    if item.kind == 0 { ehdr_offset = item.offset } else if item.kind == 1 { phdr_offset = item.offset } else { placed[item.placed].offset = item.offset }
  }

  var load_items: List[placement.LoadItem] = []
  if ehdr_listed {
    load_items += [placement.LoadItem(name: "EHDR", kind: abi.SHT_PROGBITS, address: ehdr_address, offset: ehdr_offset, size: 64, align: 8, flags: abi.PF_R)]
  }
  if phdr_listed {
    load_items += [placement.LoadItem(name: "PHDR", kind: abi.SHT_PROGBITS, address: phdr_address, offset: phdr_offset, size: phdr_size, align: 8, flags: abi.PF_R)]
  }
  for chunk in placed {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or is_tbss(chunk) { continue }
    load_items += [placement.LoadItem(name: chunk.name, kind: chunk.kind, address: chunk.address, offset: chunk.offset, size: chunk.size, align: align_of(chunk.align), flags: placement.permission_flags(chunk.flags))]
  }
  let sorted_loads = load_items |> sort-by { |item| item.address }

  var segments: List[plan.Segment] = []
  if phdr_listed {
    segments += [plan.Segment(kind: abi.PT_PHDR, flags: abi.PF_R, offset: phdr_offset, address: phdr_address, file_size: phdr_size, memory_size: phdr_size, align: 8)]
  }
  if let interp = segment_named(placed, ".interp") {
    if interp.flags.word_and(abi.SHF_ALLOC) != 0 {
      segments += [plan.Segment(kind: abi.PT_INTERP, flags: abi.PF_R, offset: interp.offset, address: interp.address, file_size: interp.size, memory_size: interp.size, align: align_of(interp.align))]
    }
  }
  let loadable = [chunk for chunk in placed if chunk.flags.word_and(abi.SHF_ALLOC) != 0 and !is_tbss(chunk)] |> sort-by { |chunk| chunk.address }
  segments += notes.segments(loadable)
  segments += placement.load_segments(sorted_loads, page)
  if pie {
    if let dynamic = segment_named(placed, ".dynamic") {
      if dynamic.size != 0 {
        segments += [plan.Segment(kind: abi.PT_DYNAMIC, flags: placement.permission_flags(dynamic.flags), offset: dynamic.offset, address: dynamic.address, file_size: dynamic.size, memory_size: dynamic.size, align: 8)]
      }
    }
  }
  if let template = template_segment(placed) {
    segments += [template ?? plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 1)]
  }
  if let frame = segment_named(placed, ehframe.HEADER_NAME) {
    if frame.flags.word_and(abi.SHF_ALLOC) != 0 {
      segments += [plan.Segment(kind: abi.PT_GNU_EH_FRAME, flags: abi.PF_R, offset: frame.offset, address: frame.address, file_size: frame.size, memory_size: frame.size, align: 4)]
    }
  }
  if let note = segment_named(placed, property.SECTION) {
    if note.flags.word_and(abi.SHF_ALLOC) != 0 {
      segments += [plan.Segment(kind: abi.PT_GNU_PROPERTY, flags: abi.PF_R, offset: note.offset, address: note.address, file_size: note.size, memory_size: note.size, align: align_of(note.align))]
    }
  }
  segments += [plan.Segment(kind: abi.PT_GNU_STACK, flags: abi.PF_R + abi.PF_W, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 16)]

  var addresses: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var positions: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  for chunk in placed {
    let alloc = chunk.flags.word_and(abi.SHF_ALLOC) != 0
    for piece in chunk.pieces {
      if alloc { addresses[piece.object][piece.section] = chunk.address + piece.offset } else { positions[piece.object][piece.section] = piece.offset }
    }
  }
  Ok(plan.Layout(
    chunks: placed, segments: segments, addresses: addresses, file_size: file_offset, positions: positions,
    ordered: true, ehdr_address: if ehdr_listed { ehdr_address } else { 0 }, phdr_address: if phdr_listed { phdr_address } else { 0 },
    phdr_offset: phdr_offset, ehdr_alloc: ehdr_listed, phdr_alloc: phdr_listed, order_symbols: order_addresses,
  ))
}

## Lays out chunks in --section-order order. The program header table's size depends on the final segment count, so
## the layout repeats until the count agrees.
export pure layout(resolution: plan.Resolution, chunks: List[plan.Chunk], machine: request.Machine, limits: request.Limits, kind: request.OutputKind, base: Int, prepared: placement.Prepared) -> Result[plan.Layout, failure.LinkError] {
  var guess = 1
  var result = attempt(resolution, chunks, machine, limits, kind, base, prepared, guess)?
  for _ in range(16) {
    if result.segments.len() == guess { break }
    guess = result.segments.len()
    result = attempt(resolution, chunks, machine, limits, kind, base, prepared, guess)?
  }
  Ok(result)
}

## The global symbols named by --section-order `!NAME` entries, placed at their token's address.
export pure symbols_part(wanted: request.Request) -> linker.Part {
  var symbols: List[object.Symbol] = []
  var seen: Map[Bool] = {}
  for order in wanted.section_order {
    match order {
      request.OrderSymbol(name) => {
        if name not in seen {
          seen[name] = true
          symbols += [object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.OrderSymbol(name))]
        }
      }
      else => ()
    }
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}
