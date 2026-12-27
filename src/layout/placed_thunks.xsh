##! Range extension thunks for layouts that place output sections at explicit addresses. Each executable output
##! section gets thunk groups after batches of its members, and branches reach entries in their own section.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.thunks
use src.reloc.arm64
use src.resolve.symbols
use src.version.names as symnames

## One thunk entry before its final address and instruction bytes are known.
export type Pending = {name: Str, chunk: Int, offset: Int, target: Int}

## The chunks with thunk gaps reserved, the entries waiting for final addresses, and whether any chunk changed.
export type Placement = {chunks: List[plan.Chunk], entries: List[Pending], changed: Bool}

type Info = {address: Int, base: Str}
type Batch = {before: Int, entries: List[Info]}
type RawEntry = {name: Str, chunk: Int, offset: Int, target: Int}
type ChunkPlan = {chunk: plan.Chunk, entries: List[RawEntry], next: Int}

pure align_of(value: Int) -> Int {
  if value < 1 { 1 } else { value }
}

pure reachable(distance: Int) -> Bool {
  distance >= 0 - thunks.REACH and distance < thunks.REACH
}

pure target_info(layout: plan.Layout, resolution: plan.Resolution, piece: plan.Piece, symbol_index: Int, addend: Int) -> Result[Info?, failure.LinkError] {
  let site = symbols.definition(resolution, piece.object, symbol_index)?
  if site == null { return Ok(null) }
  let found = site ?? plan.Site(object: 0, symbol: 0)
  let table = resolution.objects[found.object].symbols
  let value = table.values[found.symbol]
  let name = table.names[found.symbol]
  let tag = object.symbol_place_tag(table, found.symbol)
  var address: Int? = null
  if tag == object.PLACE_IN_SECTION {
    let index = table.sections[found.symbol]
    if index < layout.addresses[found.object].len() {
      let base = layout.addresses[found.object][index]
      if base != null { address = (base ?? 0) + value + addend }
    }
  } else if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[found.symbol]
    let subsections = table.subsections
    let index = if subsections != null { subsections[found.symbol] } else { -1 }
    if owner < layout.addresses.len() and index < layout.addresses[owner].len() {
      let base = layout.addresses[owner][index]
      if base != null { address = (base ?? 0) + value + addend }
    }
  } else if tag == object.PLACE_ABSOLUTE {
    address = value + addend
  }
  if address == null { return Ok(null) }
  var base = symnames.base(name)
  if base == "" {
    if tag == object.PLACE_IN_SECTION {
      base = resolution.objects[found.object].sections[table.sections[found.symbol]].name
    } else if tag == object.PLACE_IN_OBJECT {
      let owner = table.sections[found.symbol]
      let subsections = table.subsections
      let index = if subsections != null { subsections[found.symbol] } else { -1 }
      base = resolution.objects[owner].sections[index].name
    }
  }
  if base == "" { base = ".text" }
  Ok(Info(address: address ?? 0, base: base))
}

pure sorted_targets(items: List[Info]) -> List[Info] {
  items |> sort-by .address
}

pure same_chunk(before: plan.Chunk, after: plan.Chunk) -> Bool {
  if before.size != after.size or before.align != after.align or before.pieces.len() != after.pieces.len() { return false }
  for index, piece in before.pieces {
    let other = after.pieces[index]
    if piece.object != other.object or piece.section != other.section or piece.offset != other.offset { return false }
  }
  true
}

pure plan_chunk(chunk_index: Int, chunk: plan.Chunk, layout: plan.Layout, resolution: plan.Resolution, machine: request.Machine, first_group: Int) -> Result[ChunkPlan, failure.LinkError] {
  if machine is request.Amd64 or chunk.flags.word_and(abi.SHF_ALLOC) == 0 or chunk.flags.word_and(abi.SHF_EXECINSTR) == 0 or chunk.pieces.is_empty() {
    return Ok(ChunkPlan(chunk: chunk, entries: [], next: first_group))
  }
  var batches: List[Batch] = []
  var current: List[Info] = []
  var seen: Map[Bool] = {}
  var batch_start = chunk.pieces[0].offset
  var batch_piece = 0
  var piece_index = 0
  for piece in chunk.pieces {
    if piece_index > batch_piece and piece.offset >= batch_start + thunks.BATCH {
      if !current.is_empty() {
        batches += [Batch(before: piece_index, entries: sorted_targets(current))]
      }
      current = []
      seen = {}
      batch_start = piece.offset
      batch_piece = piece_index
    }
    let unit = resolution.objects[piece.object]
    let relocations = unit.relocations[piece.section]
    let entry_kinds = relocations.kinds
    let entry_offsets = relocations.offsets
    let entry_symbols = relocations.symbols
    let entry_addends = relocations.addends
    for entry_index in range(object.relocation_count(relocations)) {
      if !arm64.branch(entry_kinds[entry_index]) { continue }
      let info = target_info(layout, resolution, piece, entry_symbols[entry_index], entry_addends[entry_index])?
      if info == null { continue }
      let target = info ?? Info(address: 0, base: "")
      let source = chunk.address + piece.offset + entry_offsets[entry_index]
      if reachable(target.address - source) { continue }
      let key = f"{target.address}"
      if key in seen { continue }
      seen[key] = true
      current += [target]
    }
    piece_index += 1
  }
  if !current.is_empty() {
    batches += [Batch(before: chunk.pieces.len(), entries: sorted_targets(current))]
  }
  var sections: List[thunks.Section] = []
  for piece in chunk.pieces {
    let section = resolution.objects[piece.object].sections[piece.section]
    sections += [thunks.Section(size: section.size, align: align_of(section.align))]
  }
  var before: List[Int] = []
  var counts: List[Int] = []
  for batch in batches {
    before += [batch.before]
    counts += [batch.entries.len()]
  }
  let laid = thunks.place(sections, before, counts)
  var pieces: List[plan.Piece] = []
  for index, piece in chunk.pieces {
    pieces += [{...piece, offset: laid.offsets[index]}]
  }
  let align = if batches.is_empty() or chunk.align >= thunks.ENTRY_ALIGN { chunk.align } else { thunks.ENTRY_ALIGN }
  let changed_chunk = {...chunk, align: align, size: laid.size, pieces: pieces}
  var entries: List[RawEntry] = []
  var group = first_group
  for group_index, batch in batches {
    for rank, info in batch.entries {
      let offset = laid.group_offsets[group_index] + rank * thunks.ENTRY_ALIGN
      entries += [RawEntry(name: f"{info.base}$thunk{group}", chunk: chunk_index, offset: offset, target: info.address)]
    }
    group += 1
  }
  Ok(ChunkPlan(chunk: changed_chunk, entries: entries, next: group))
}

## Plans the thunk gaps and entries for a layout whose addresses are assigned.
export pure adjust(layout: plan.Layout, resolution: plan.Resolution, machine: request.Machine) -> Result[Placement, failure.LinkError] {
  var chunks: List[plan.Chunk] = []
  var entries: List[Pending] = []
  var next = 0
  var changed = false
  for index, chunk in layout.chunks {
    let planned = plan_chunk(index, chunk, layout, resolution, machine, next)?
    if !same_chunk(chunk, planned.chunk) { changed = true }
    chunks += [planned.chunk]
    for entry in planned.entries {
      entries += [Pending(name: entry.name, chunk: entry.chunk, offset: entry.offset, target: entry.target)]
    }
    next = planned.next
  }
  Ok(Placement(chunks: chunks, entries: entries, changed: changed))
}

## The placed thunk entries with their final addresses and instruction bytes.
export pure finish(entries: List[Pending], chunks: List[plan.Chunk]) -> Result[List[plan.Thunk], failure.LinkError] {
  var built: List[plan.Thunk] = []
  for entry in entries {
    let chunk = chunks[entry.chunk]
    let address = chunk.address + entry.offset
    let field = match arm64.thunk_entry(entry.target, address) {
      Ok(encoded) => encoded
      Err(problem) => { return Err(failure.LinkError.Overflow(input: "thunk entry", section: chunk.name, offset: entry.offset, message: f"{chunk.name}+{entry.offset}: thunk entry for {entry.name}: {problem.message}")) }
    }
    built += [plan.Thunk(name: entry.name, chunk: entry.chunk, offset: entry.offset, address: address, target: entry.target, bytes: field)]
  }
  Ok(built)
}
