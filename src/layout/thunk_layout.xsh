##! Connects the arm64 range extension thunk planner to layout: thunk groups occupy gaps of `.text`, their entries
##! become stubs in the output and their symbols are named as the donor names them.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.thunks
use src.reloc.arm64
use src.resolve.symbols

## One planned thunk entry before the output addresses are known. Its target offset is relative to the start of its chunk.
export type Pending = {name: Str, chunk: Int, offset: Int, target: Int}

## The chunks with thunk gaps reserved, and the thunk entries waiting for final addresses.
export type Placement = {chunks: List[plan.Chunk], entries: List[Pending]}

pure zeros(length: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(length) {
    Ok(data) => Ok(data)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {length} bytes"))
  }
}

pure text_chunk(chunks: List[plan.Chunk]) -> Int {
  for index, chunk in chunks {
    if chunk.name == ".text" and chunk.flags.word_and(abi.SHF_ALLOC) != 0 and chunk.flags.word_and(abi.SHF_EXECINSTR) != 0 { return index }
  }
  0 - 1
}

## Reserves room for thunk groups in `.text` and records where each entry goes. Leaves chunks untouched when every
## call is in reach, so an output without a far call keeps its exact bytes.
export pure place(chunks: List[plan.Chunk], resolution: plan.Resolution, machine: request.Machine) -> Result[Placement, failure.LinkError] {
  if machine is request.Amd64 { return Ok(Placement(chunks: chunks, entries: [])) }
  let found = text_chunk(chunks)
  if found < 0 { return Ok(Placement(chunks: chunks, entries: [])) }
  let chunk = chunks[found]
  var sections: List[thunks.Section] = []
  var index_of: Map[Int] = {}
  for position, piece in chunk.pieces {
    let section = resolution.objects[piece.object].sections[piece.section]
    index_of[f"{piece.object} {piece.section}"] = position
    sections += [thunks.Section(size: section.size, align: section.align)]
  }
  var calls: List[thunks.Call] = []
  var names: Map[Str] = {}
  for section_index, piece in chunk.pieces {
    let unit = resolution.objects[piece.object]
    let relocations = unit.relocations[piece.section]
    let entry_kinds = relocations.kinds
    let entry_offsets = relocations.offsets
    let entry_symbols = relocations.symbols
    let entry_addends = relocations.addends
    for entry_index in range(object.relocation_count(relocations)) {
      if !arm64.branch(entry_kinds[entry_index]) { continue }
      let site = symbols.definition(resolution, piece.object, entry_symbols[entry_index])?
      if site == null { continue }
      let target_table = resolution.objects[site.object].symbols
      let target_tag = object.symbol_place_tag(target_table, site.symbol)
      var owner = 0 - 1
      var section = 0 - 1
      if target_tag == object.PLACE_IN_SECTION {
        owner = site.object
        section = target_table.sections[site.symbol]
      } else if target_tag == object.PLACE_IN_OBJECT {
        owner = target_table.sections[site.symbol]
        let subsections = target_table.subsections
        section = if subsections != null { subsections[site.symbol] } else { -1 }
      }
      if section < 0 { continue }
      let at = index_of.get(f"{owner} {section}")
      if at is Err(_) { continue }
      let target_section = at ?? 0
      let target_offset = target_table.values[site.symbol] + entry_addends[entry_index]
      let key = f"{target_section} {target_offset}"
      if key not in names or (names.get(key) ?? "") == "" {
        let target_name = target_table.names[site.symbol]
        let named = if target_name != "" { target_name } else { resolution.objects[owner].sections[section].name }
        names[key] = named
      }
      calls += [thunks.Call(section: section_index, offset: entry_offsets[entry_index], target_section: target_section, target_offset: target_offset)]
    }
  }
  if calls.is_empty() { return Ok(Placement(chunks: chunks, entries: [])) }
  let planned = thunks.plan(sections, calls)?
  if planned.groups.is_empty() { return Ok(Placement(chunks: chunks, entries: [])) }
  var pieces: List[plan.Piece] = []
  for position, piece in chunk.pieces {
    pieces += [{...piece, offset: planned.offsets[position]}]
  }
  let align = if chunk.align < thunks.ENTRY_ALIGN { thunks.ENTRY_ALIGN } else { chunk.align }
  var changed = chunks
  changed[found] = {...chunk, align: align, size: planned.size, pieces: pieces}
  var entries: List[Pending] = []
  for group_index, group in planned.groups {
    for entry_index, target in group.targets {
      let offset = group.offset + entry_index * thunks.ENTRY_ALIGN
      let target_offset = planned.offsets[target.section] + target.offset
      let key = f"{target.section} {target.offset}"
      let base = names.get(key) ?? ".text"
      entries += [Pending(name: f"{base}$thunk{group_index}", chunk: found, offset: offset, target: target_offset)]
    }
  }
  Ok(Placement(chunks: changed, entries: entries))
}

## Gives the planned entries their final addresses and instruction bytes.
export pure finish(placement: Placement, chunks: List[plan.Chunk]) -> Result[List[plan.Thunk], failure.LinkError] {
  var built: List[plan.Thunk] = []
  for entry in placement.entries {
    let chunk = chunks[entry.chunk]
    let address = chunk.address + entry.offset
    let target = chunk.address + entry.target
    let field = match arm64.thunk_entry(target, address) {
      Ok(encoded) => encoded
      Err(problem) => { return Err(failure.LinkError.Overflow(input: "thunk entry", section: chunk.name, offset: entry.offset, message: f"{chunk.name}+{entry.offset}: thunk entry for {entry.name}: {problem.message}")) }
    }
    built += [plan.Thunk(name: entry.name, chunk: entry.chunk, offset: entry.offset, address: address, target: target, bytes: field)]
  }
  Ok(built)
}

## The address of the reachable thunk entry for target nearest to place, or null when the layout has none.
export pure entry_for(layout: plan.Layout, place: Int, target: Int) -> Int? {
  var best: Int? = null
  var best_length = 0
  for thunk in layout.thunks {
    if thunk.target != target { continue }
    let distance = thunk.address - place
    if distance < 0 - thunks.REACH or distance >= thunks.REACH { continue }
    let length = if distance < 0 { 0 - distance } else { distance }
    if best == null or length < best_length {
      best = thunk.address
      best_length = length
    }
  }
  best
}

## The bytes of one chunk's padding from start to end, with thunk entries overwriting their slot.
export pure fill_gap(layout: plan.Layout, chunk: Int, start: Int, end: Int) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  var cursor = start
  for thunk in layout.thunks {
    if thunk.chunk != chunk { continue }
    let at = thunk.offset
    if at < start or at >= end { continue }
    if at < cursor { return Err(failure.malformed("thunk layout", f"thunk {thunk.name} overlaps another in a gap")) }
    if at > cursor { parts += [zeros(at - cursor)?] }
    if at + thunk.bytes.len() > end { return Err(failure.malformed("thunk layout", f"thunk {thunk.name} crosses the end of a gap")) }
    parts += [thunk.bytes]
    cursor = at + thunk.bytes.len()
  }
  if end > cursor { parts += [zeros(end - cursor)?] }
  Ok(bytes.concat(parts))
}
