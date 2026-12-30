##! Assigns every loaded input section an output section, a file offset and an address.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.debug_sort
use src.layout.initfini
use src.layout.names
use src.layout.notes
use src.layout.placement
use src.layout.relro
use src.layout.section_order
use src.layout.section_start
use src.layout.segments as segs
use src.layout.thunk_layout
use src.linker.buildid
use src.linker.ehframe
use src.linker.property
use src.resolve.symbols

const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
# The section flags an ordinary output section takes from its inputs: write, alloc, exec and TLS.
const CHUNK_FLAGS = 1031
# A merged section of the linker's object keeps merge and strings too.
const MERGED_CHUNK_FLAGS = 1079
const DROPPED_NAMES = [".note.GNU-stack"]
const SHT_LLVM_ADDRSIG = 1879002115
const NOT_LOADED = 4

## Rounds value up to a power of two.
export pure align_up(value: Int, align: Int) -> Int {
  if align <= 1 { value } else { (value + align - 1).word_and(0 - align) }
}

pure output_name(name: Str, kind: Int, merged: Bool, prepared: placement.Prepared) -> Str {
  names.output_name(name, kind, merged, prepared)
}

pure is_tls(flags: Int) -> Bool {
  flags.word_and(abi.SHF_TLS) != 0
}

# The zero-filled part of the thread-local template. It has addresses in the template but takes none of the address space.
pure is_tbss(kind: Int, flags: Int) -> Bool {
  is_tls(flags) and kind == abi.SHT_NOBITS
}

# Sections with equal rank share a segment. The order is read-only, code, data, zero-filled data, and last the sections
# that are in the file but not in memory. Thread-local sections are data: .tdata and .tbss lead the data segment, and
# .tbss is not zero-filled memory.
pure rank(kind: Int, flags: Int) -> Int {
  if flags.word_and(abi.SHF_ALLOC) == 0 { return NOT_LOADED }
  if flags.word_and(abi.SHF_EXECINSTR) != 0 { return 1 }
  if flags.word_and(abi.SHF_WRITE) == 0 { return 0 }
  if kind == abi.SHT_NOBITS and !is_tls(flags) { 3 } else { 2 }
}

# The order of output sections: by rank, and within the data rank .tdata, then .tbss, then the rest.
pure order(kind: Int, flags: Int) -> Int {
  let sub_order = if !is_tls(flags) { 2 } else if kind == abi.SHT_NOBITS { 1 } else { 0 }
  rank(kind, flags) * 4 + sub_order
}

const SHT_HASH = 5
const SHT_DYNSYM = 11
const SHT_GNU_HASH = 1879048182
const SHT_RELR = 19
const SHT_ANDROID_RELA = 1610612738
const SHT_ANDROID_RELR = 1879047936
const SHT_GNU_VERDEF = 1879048189
const SHT_GNU_VERNEED = 1879048190
const SHT_GNU_VERSYM = 1879048191

# The tables the linker adds to a position-independent output: its dynamic relocations, symbol, string and version tables.
pure linker_table(unit: object.Object, section: object.Section) -> Bool {
  unit.name == "<linker>" and (section.kind in [abi.SHT_RELA, SHT_ANDROID_RELA, SHT_RELR, SHT_ANDROID_RELR, abi.SHT_DYNAMIC, SHT_HASH, SHT_DYNSYM, SHT_GNU_HASH, SHT_GNU_VERDEF, SHT_GNU_VERNEED, SHT_GNU_VERSYM] or section.name in [".dynstr", ".interp"])
}

pure admitted(unit: object.Object, section: object.Section, prepared: placement.Prepared) -> Result[Bool, failure.LinkError] {
  let discarded = placement.discarded(prepared, section.name)
  if discarded { return Ok(false) }
  if section.kind == SHT_LLVM_ADDRSIG or section.kind == abi.SHT_AARCH64_ATTRIBUTES { return Ok(false) }
  if section.kind == abi.SHT_NULL or (section.size == 0 and unit.name == "<linker>" and section.name != ".relr.dyn") or section.kind == abi.SHT_SYMTAB or section.kind == abi.SHT_SYMTAB_SHNDX or section.kind == abi.SHT_GROUP or (section.kind == abi.SHT_STRTAB and !(unit.name == "<linker>" and section.name == ".dynstr")) or (section.kind == abi.SHT_RELA and !linker_table(unit, section)) { return Ok(false) }
  if section.flags.word_and(abi.SHF_EXCLUDE) != 0 or section.name in DROPPED_NAMES { return Ok(false) }
  # An identifier from an earlier link is not this output's.
  if section.name == buildid.SECTION and unit.name != "<linker>" { return Ok(false) }
  if section.name == property.SECTION and unit.name != "<linker>" { return Ok(false) }
  if section.flags.word_and(abi.SHF_ALLOC) == 0 {
    if section.flags.word_and(abi.SHF_TLS) != 0 or !placement.known_section_type(section.kind, section.flags, unit.machine) { return Err(failure.unsupported(f"{unit.name}: section {section.name} of type {section.kind} that is not loaded")) }
    return Ok(true)
  }
  if section.kind != abi.SHT_PROGBITS and section.kind != abi.SHT_NOBITS and section.kind != abi.SHT_NOTE and !linker_table(unit, section) and initfini.output_name(section.name, section.kind) == null and section.name != ".eh_frame" {
    return Err(failure.unsupported(f"{unit.name}: {section.name}: unsupported section type: {placement.hex(section.kind)}"))
  }
  Ok(true)
}

# Whether a writable section is read-only once the program is relocated. Thread-local ones are: they are only a template.
pure in_region(chunk: plan.Chunk, bind_now: Bool) -> Bool {
  is_tls(chunk.flags) or relro.covers_with_plt(chunk.name, bind_now)
}

# Within a rank, a position-independent output puts the dynamic relocations first and the RELRO region before other data.
# Thread-local sections stay together at the start of the data either way.
pure text_priority(name: Str) -> Int {
  if name == ".init" { return -4 }
  if name == ".fini" { return -3 }
  if name == ".text.startup" { return -2 }
  if name == ".text.exit" { return -1 }
  0
}

# Keeps the primary order dominant while a note's alignment sorts it before a less aligned one, as the donor's
# -(sh_addralign) tie does.
const ORDER_SCALE = 4398046511104
const NOTE_ALIGN_LIMIT = 1099511627776

pure sort_key(chunk: plan.Chunk, pie: Bool, bind_now: Bool) -> Int {
  let section_rank = rank(chunk.kind, chunk.flags)
  let tie = if section_rank == 1 { text_priority(chunk.name) + 8 } else { 8 }
  var base = section_rank * 16 + order(chunk.kind, chunk.flags) % 4
  let alloc_note = section_rank == 0 and chunk.kind == abi.SHT_NOTE and chunk.flags.word_and(abi.SHF_ALLOC) != 0
  if alloc_note {
    base = 1
  } else if pie and section_rank == 0 {
    let lead = relro.leading(chunk.name)
    base = if lead >= 1 { lead + 1 } else { lead }
  } else if pie and section_rank == 2 and !is_tls(chunk.flags) {
    base = section_rank * 16 + 2 + relro.order_with_plt(chunk.name, bind_now)
  } else if pie and section_rank == 3 and !is_tls(chunk.flags) and relro.covers_with_plt(chunk.name, bind_now) {
    base = 42
  }
  let note_rank = if chunk.kind == abi.SHT_NOTE {
    let align = if chunk.align > NOTE_ALIGN_LIMIT { NOTE_ALIGN_LIMIT } else { chunk.align }
    0 - align
  } else { 0 }
  (base * 16 + tie) * ORDER_SCALE + note_rank
}

pure gather(objects: List[object.Object], pie: Bool, bind_now: Bool, prepared: placement.Prepared, order_regular: Bool, binary: Bool, sort_debug: Bool = false) -> Result[List[plan.Chunk], failure.LinkError] {
  var chunks: List[plan.Chunk] = []
  var known: Map[Int] = {}
  for object_index, unit in objects {
    for section_index, section in unit.sections {
      let admitted_section = admitted(unit, section, prepared)?
      if !admitted_section { continue }
      if binary and section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let merged_name = unit.name == "<linker>" and section.flags.word_and(abi.SHF_MERGE) != 0
      let name = output_name(section.name, section.kind, merged_name, prepared)
      let key = name
      let merged = unit.name == "<linker>" and section.flags.word_and(abi.SHF_MERGE) != 0
      if key not in known {
        known[key] = chunks.len()
        var entry_size = 0
        if merged {
          entry_size = section.entry_size
        } else {
          let table_section = linker_table(unit, section)
          if table_section { entry_size = section.entry_size }
        }
        let link = if unit.name == "<linker>" { section.link } else { 0 }
        let info = if unit.name == "<linker>" { section.info } else { 0 }
        chunks += [plan.Chunk(name: name, kind: section.kind, flags: 0, align: 1, address: 0, offset: 0, size: 0, pieces: [], entry_size: entry_size, link: link, info: info)]
      }
      let at = known.get(key) ?? 0
      let offset = align_up(chunks[at].size, section.align)
      let taken = if merged { MERGED_CHUNK_FLAGS } else { CHUNK_FLAGS }
      chunks[at].flags = chunks[at].flags.word_or(section.flags.word_and(taken))
      if merged and chunks[at].entry_size == 0 { chunks[at].entry_size = section.entry_size }
      chunks[at].align = if section.align > chunks[at].align { section.align } else { chunks[at].align }
      chunks[at].size = offset + section.size
      chunks[at].pieces += [plan.Piece(object: object_index, section: section_index, offset: offset)]
      if section.kind != abi.SHT_NOBITS { chunks[at].kind = section.kind }
    }
  }
  let aligned = placement.section_aligned(chunks, prepared)
  let ordered = debug_sort.sort_chunks(placement.ordered_members(aligned, objects, prepared), objects, sort_debug)
  if !order_regular { return Ok(ordered) }
  var code: List[plan.Chunk] = []
  for chunk in ordered {
    let chunk_rank = rank(chunk.kind, chunk.flags)
    if chunk_rank == 1 { code += [chunk] }
  }
  code = code |> sort-by { |chunk| chunk.name }
  var named: List[plan.Chunk] = []
  var code_at = 0
  for chunk in ordered {
    let chunk_rank = rank(chunk.kind, chunk.flags)
    if chunk_rank == 1 {
      named += [code[code_at]]
      code_at += 1
    } else {
      named += [chunk]
    }
  }
  Ok(named |> sort-by .name |> sort-by { |chunk| sort_key(chunk, pie, bind_now) })
}

## The number of output chunks when some defined dynamic symbol would land in a section header index past the 16-bit
## field, or null otherwise. The dynamic symbol table has no extended section index table, so the donor refuses such an
## output when it writes .dynsym; checking the gathered order first avoids laying out a huge output only to refuse it.
export pure dynsym_over_limit(resolution: plan.Resolution, machine: request.Machine, kind: request.OutputKind = request.Static, bind_now: Bool = false, options: segs.Options = segs.Options(), settings: placement.Settings = placement.Settings(), sort_debug: Bool = false) -> Result[Int?, failure.LinkError] {
  if !settings.section_order.is_empty() or !settings.section_start.is_empty() { return Ok(null) }
  let prepared = placement.prepare(settings)?
  let policy = segs.policy(machine, options)?
  let pie = relro.position_independent(kind)
  let ordered = pie or kind == request.Exec or kind == request.Static
  let chunks = gather(resolution.objects, ordered, bind_now, prepared, prepared.section_order.is_empty(), policy.binary, sort_debug)?
  if chunks.len() < abi.SHN_LORESERVE { return Ok(null) }
  let owner = resolution.objects.len() - 1
  if owner < 0 or resolution.objects[owner].name != "<linker>" { return Ok(null) }
  let unit = resolution.objects[owner]
  var dynsym = 0 - 1
  for index, section in unit.sections {
    if section.name == ".dynsym" and section.kind != abi.SHT_NULL { dynsym = index }
  }
  if dynsym < 0 { return Ok(null) }
  var places: Map[Int] = {}
  for position, chunk in chunks {
    for piece in chunk.pieces { places[f"{piece.object} {piece.section}"] = position }
  }
  let fills = unit.relocations[dynsym]
  for number in range(object.relocation_count(fills)) {
    let site = symbols.definition(resolution, owner, fills.symbols[number])?
    if site == null { continue }
    let found = site ?? plan.Site(object: 0, symbol: 0)
    let known = resolution.objects[found.object].symbols
    let tag = object.symbol_place_tag(known, found.symbol)
    var at = 0 - 1
    if tag == object.PLACE_IN_SECTION {
      let index = known.sections[found.symbol]
      match places.get(f"{found.object} {index}") {
        Ok(position) => { at = position }
        Err(_) => ()
      }
    } else if tag == object.PLACE_IN_OBJECT {
      let sec_owner = known.sections[found.symbol]
      let subsections = known.subsections
      let index = if subsections != null { subsections[found.symbol] } else { -1 }
      match places.get(f"{sec_owner} {index}") {
        Ok(position) => { at = position }
        Err(_) => ()
      }
    }
    if at >= abi.SHN_LORESERVE - 1 { return Ok(chunks.len()) }
  }
  Ok(null)
}

# The PT_TLS segment: from the first thread-local chunk through the last. .tdata is its file contents, .tbss its tail.
pure template_segment(chunks: List[plan.Chunk], page: Int) -> plan.Segment {
  let members = [chunk for chunk in chunks if is_tls(chunk.flags)]
  let first = members[0]
  var end = first.address
  var contents = 0
  var align = 1
  for chunk in members {
    if chunk.address + chunk.size > end { end = chunk.address + chunk.size }
    if !is_tbss(chunk.kind, chunk.flags) { contents = chunk.address + chunk.size - first.address }
    if chunk.align > align { align = chunk.align }
  }
  let offset = if first.kind == abi.SHT_NOBITS { first.address % page } else { first.offset }
  plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: offset, address: first.address, file_size: contents, memory_size: end - first.address, align: align)
}

# The sections in a PT_LOAD segment: every allocated chunk except the zero-filled tail of the thread template.
type LoadItem = {flags: Int, address: Int, offset: Int, size: Int, kind: Int, align: Int}

type Placed = {
  chunks: List[plan.Chunk],
  addresses: List[List[Int?]],
  positions: List[List[Int?]],
  segments: List[plan.Segment],
  file_size: Int,
}

pure in_relro_chunk(chunk: plan.Chunk, relro_enabled: Bool, bind_now: Bool) -> Bool {
  let own_rank = rank(chunk.kind, chunk.flags)
  relro_enabled and (own_rank == 2 or own_rank == 3) and in_region(chunk, bind_now) and !is_tbss(chunk.kind, chunk.flags)
}

# The donor's .relro_padding section fills the zero-filled tail that extends the RELRO region to the page boundary.
# It is an empty NOBITS section, but without it a strip pass would cut the segment's memory size back to its last
# real section and leave the RELRO page partly unmapped when the next page is far away.
pure with_relro_padding(chunks: List[plan.Chunk], relro_enabled: Bool, bind_now: Bool) -> List[plan.Chunk] {
  if !relro_enabled { return chunks }
  var last = 0 - 1
  for index, chunk in chunks {
    if in_relro_chunk(chunk, relro_enabled, bind_now) {
      last = index
    } else if is_tbss(chunk.kind, chunk.flags) {
      # The zero-filled thread template is in the region and takes no address space, so the padding stays after it.
      if last >= 0 { last = index }
    } else if last >= 0 {
      break
    }
  }
  if last < 0 { return chunks }
  let pad = plan.Chunk(name: ".relro_padding", kind: abi.SHT_NOBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 1, address: 0, offset: 0, size: 0, pieces: [])
  var out: List[plan.Chunk] = []
  for index, chunk in chunks {
    out += [chunk]
    if index == last { out += [pad] }
  }
  out
}

pure load_segment_align(first: LoadItem, policy: segs.Policy) -> Int {
  if policy.nmagic or policy.omagic { first.align } else if first.align > policy.page { first.align } else { policy.page }
}

# Builds one PT_LOAD per run of contiguous chunks that can share it, as the donor's create_phdr does. A chunk that
# cannot keep the segment's address-to-offset delta starts another segment.
pure load_segments(chunks: List[plan.Chunk], headers: Int, base: Int, policy: segs.Policy) -> List[plan.Segment] {
  var items: List[LoadItem] = []
  if !policy.binary {
    items += [LoadItem(flags: segs.header_flags(policy), address: base, offset: 0, size: headers, kind: abi.SHT_PROGBITS, align: segs.header_align(policy))]
  }
  for chunk in chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or is_tbss(chunk.kind, chunk.flags) { continue }
    items += [LoadItem(flags: segs.flags(chunk, policy), address: chunk.address, offset: chunk.offset, size: chunk.size, kind: chunk.kind, align: chunk.align)]
  }
  var found: List[plan.Segment] = []
  var at = 0
  while at < items.len() {
    let first = items[at]
    at += 1
    let start_offset = if first.kind == abi.SHT_NOBITS { first.address % policy.page } else { first.offset }
    var segment = plan.Segment(
      kind: abi.PT_LOAD, flags: first.flags, offset: start_offset, address: first.address,
      file_size: if first.kind == abi.SHT_NOBITS { 0 } else { first.size },
      memory_size: first.size, align: load_segment_align(first, policy),
    )
    let delta = first.address - start_offset
    while at < items.len() {
      let next = items[at]
      if next.flags != first.flags { break }
      if next.kind == abi.SHT_NOBITS {
        let align = if next.align < 1 { 1 } else { next.align }
        if delta % align != 0 { break }
      } else if next.address - next.offset != delta {
        break
      }
      let span = next.address + next.size - segment.address
      if span > segment.memory_size { segment.memory_size = span }
      if next.kind != abi.SHT_NOBITS { segment.file_size = span }
      if next.align > segment.align { segment.align = next.align }
      at += 1
    }
    found += [segment]
  }
  found
}

pure empty_segment(kind: Int) -> plan.Segment {
  plan.Segment(kind: kind, flags: 0, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 0)
}

# The program headers in the donor's order: the program header table, the interpreter, notes, loads, dynamic, thread
# template, frame table, property note, stack, RELRO, random data, and the reserved entries.
pure build_segments(chunks: List[plan.Chunk], headers: Int, base: Int, policy: segs.Policy, bind_now: Bool, relro_enabled: Bool, relro_start: Int?, relro_end: Int?, first_thread_local: Int) -> List[plan.Segment] {
  if policy.binary { return [] }
  var result: List[plan.Segment] = []
  var interp: plan.Segment? = null
  var dynamic: plan.Segment? = null
  var table: plan.Segment? = null
  var property_seg: plan.Segment? = null
  var openbsd: plan.Segment? = null
  for chunk in chunks {
    if chunk.name == ".interp" {
      interp = plan.Segment(kind: abi.PT_INTERP, flags: abi.PF_R, offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: 1)
    } else if chunk.name == ".dynamic" {
      dynamic = plan.Segment(kind: abi.PT_DYNAMIC, flags: segs.flags(chunk, policy), offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: 8)
    } else if chunk.name == ehframe.HEADER_NAME {
      table = plan.Segment(kind: abi.PT_GNU_EH_FRAME, flags: abi.PF_R, offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: 4)
    } else if chunk.name == property.SECTION {
      property_seg = plan.Segment(kind: abi.PT_GNU_PROPERTY, flags: abi.PF_R, offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: chunk.align)
    } else if chunk.name == ".openbsd.randomdata" {
      openbsd = plan.Segment(kind: abi.PT_OPENBSD_RANDOMIZE, flags: abi.PF_R + abi.PF_W, offset: chunk.offset, address: chunk.address, file_size: chunk.size, memory_size: chunk.size, align: chunk.align)
    }
  }
  if interp != null { result += [interp ?? empty_segment(abi.PT_INTERP)] }
  let loadable = [chunk for chunk in chunks if chunk.flags.word_and(abi.SHF_ALLOC) != 0 and !is_tbss(chunk.kind, chunk.flags)]
  result += notes.segments(loadable, segs.note_flags(policy))
  var loads = load_segments(chunks, headers, base, policy)
  # The RELRO region is made read-only a page at a time, so the load that carries it must map through its page-aligned
  # end even when the last section there is zero-filled and the next segment begins on the following page.
  if relro_start != null and relro_end != null {
    let start = relro_start ?? 0
    let end = relro_end ?? 0
    for index, segment in loads {
      if segment.kind == abi.PT_LOAD and segment.address <= start and start < segment.address + segment.memory_size {
        let reach = end - segment.address
        if reach > segment.memory_size { loads[index] = {...segment, memory_size: reach} }
      }
    }
  }
  result += loads
  if dynamic != null { result += [dynamic ?? empty_segment(abi.PT_DYNAMIC)] }
  if first_thread_local >= 0 { result += [template_segment(chunks, policy.page)] }
  if table != null { result += [table ?? empty_segment(abi.PT_GNU_EH_FRAME)] }
  if property_seg != null { result += [property_seg ?? empty_segment(abi.PT_GNU_PROPERTY)] }
  result += [segs.stack(policy)]
  if relro_start != null and relro_end != null {
    let start = relro_start ?? 0
    let end = relro_end ?? 0
    var first_offset = 0
    var begun = false
    var file_end = 0
    for chunk in chunks {
      if in_relro_chunk(chunk, relro_enabled, bind_now) {
        if !begun { first_offset = chunk.offset; begun = true }
        if chunk.kind != abi.SHT_NOBITS {
          let stop = chunk.offset + chunk.size
          if stop > file_end { file_end = stop }
        }
      }
    }
    let relro_size = if file_end > first_offset { file_end - first_offset } else { 0 }
    result += [plan.Segment(kind: abi.PT_GNU_RELRO, flags: abi.PF_R, offset: first_offset, address: start, file_size: relro_size, memory_size: end - start, align: 1)]
  }
  if openbsd != null { result += [openbsd ?? empty_segment(abi.PT_OPENBSD_RANDOMIZE)] }
  result += segs.spares(policy)
  let phdr_size = PROGRAM_HEADER_SIZE * (result.len() + 1)
  let phdr = plan.Segment(kind: abi.PT_PHDR, flags: abi.PF_R, offset: HEADER_SIZE, address: base + HEADER_SIZE, file_size: phdr_size, memory_size: phdr_size, align: 8)
  [phdr] + result
}

pure place_layout(base_chunks: List[plan.Chunk], resolution: plan.Resolution, limits: request.Limits, policy: segs.Policy, base: Int, headers: Int, relro_enabled: Bool, bind_now: Bool, first_thread_local: Int) -> Result[Placed, failure.LinkError] {
  let page = policy.page
  var chunks = [chunk for chunk in base_chunks]
  var addresses: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var positions: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var address = base + headers
  var template_cursor = address
  var previous_flags: Int? = if policy.binary { null } else { segs.header_flags(policy) }
  var relro_start: Int? = null
  var relro_end: Int? = null
  for index in range(chunks.len()) {
    let chunk = chunks[index]
    let own_rank = rank(chunk.kind, chunk.flags)
    if own_rank == NOT_LOADED {
      chunks[index].address = 0
      continue
    }
    let chunk_flags = segs.flags(chunk, policy)
    if previous_flags == null {
      previous_flags = chunk_flags
    } else if chunk_flags != (previous_flags ?? 0) {
      let moved = segs.advance(previous_flags ?? 0, chunk_flags, address, 0, policy)
      address = moved.address
      previous_flags = chunk_flags
      template_cursor = address
    }
    let in_relro = in_relro_chunk(chunk, relro_enabled, bind_now)
    if chunk.name == ".relro_padding" and relro_start != null and relro_end == null {
      let end = align_up(address, page)
      chunks[index].address = address
      chunks[index].size = end - address
      relro_end = end
      # The donor pads the region to the page end and advances a full page from the last chunk's end, so the next
      # chunk keeps its place in the page and its file offset in step: no zero gap is written, and the following
      # writable chunk starts its own load segment.
      address = end + address.word_and(page - 1)
      template_cursor = address
      continue
    }
    # .tbss takes no address space and stands between .tdata and the rest of the writable data, so it neither starts nor closes the region.
    let closes_relro = !in_relro and !is_tbss(chunk.kind, chunk.flags)
    if relro_start != null and relro_end == null and closes_relro {
      let end = align_up(address, page)
      relro_end = end
      address = end + address.word_and(page - 1)
      template_cursor = address
    }
    let beyond = is_tbss(chunk.kind, chunk.flags)
    let start = if beyond { align_up(template_cursor, chunk.align) } else { align_up(address, chunk.align) }
    if in_relro and relro_start == null and !beyond { relro_start = start }
    if !beyond { address = start + chunk.size }
    chunks[index].address = start
    for piece in chunk.pieces { addresses[piece.object][piece.section] = start + piece.offset }
    template_cursor = if beyond { start + chunk.size } else { address }
  }
  if relro_start != null and relro_end == null {
    let end = align_up(address, page)
    relro_end = end
  }
  var offset = if policy.binary { 0 } else { headers }
  for index in range(chunks.len()) {
    let chunk = chunks[index]
    let own_rank = rank(chunk.kind, chunk.flags)
    if chunk.kind == abi.SHT_NOBITS {
      chunks[index].offset = offset
      if own_rank == NOT_LOADED {
        for piece in chunk.pieces { positions[piece.object][piece.section] = piece.offset }
      }
      continue
    }
    let at = if policy.binary {
      chunk.address - base
    } else if chunk.flags.word_and(abi.SHF_ALLOC) != 0 {
      let align = if chunk.align > page { chunk.align } else { page }
      placement.align_with_skew(offset, align, chunk.address)
    } else {
      placement.rounded(offset, chunk.align)
    }
    if at < 0 or at + chunk.size > limits.output_bytes {
      return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes"))
    }
    chunks[index].offset = at
    if own_rank == NOT_LOADED {
      for piece in chunk.pieces { positions[piece.object][piece.section] = piece.offset }
    }
    offset = at + chunk.size
  }
  if offset > limits.output_bytes {
    return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes"))
  }
  let segments = build_segments(chunks, headers, base, policy, bind_now, relro_enabled, relro_start, relro_end, first_thread_local)
  Ok(Placed(chunks: chunks, addresses: addresses, positions: positions, segments: segments, file_size: offset))
}

## Lays out an output. Segments with different permissions never share a page. Thread-local sections form a PT_TLS segment
## inside the data segment. A position-independent output has base address 0, and its RELRO region (see
## src/layout/relro.xsh) comes first among the writable sections and ends on a page boundary.
export pure arrange(resolution: plan.Resolution, machine: request.Machine, limits: request.Limits, kind: request.OutputKind = request.Static, bind_now: Bool = false, options: segs.Options = segs.Options(), settings: placement.Settings = placement.Settings(), sort_debug: Bool = false) -> Result[plan.Layout, failure.LinkError] {
  let prepared = placement.prepare(settings)?
  let policy = segs.policy(machine, options)?
  let page = policy.page
  let pie = relro.position_independent(kind)
  let ordered = pie or kind == request.Exec or kind == request.Static
  let base = placement.base_address(prepared, kind, page)?
  var chunks = gather(resolution.objects, ordered, bind_now, prepared, prepared.section_order.is_empty(), policy.binary, sort_debug)?
  segs.check(chunks, policy)?
  if !prepared.section_order.is_empty() {
    let ordered = section_order.layout(resolution, chunks, machine, limits, kind, base, prepared, policy)?
    return Ok({...ordered, segments: placement.apply_physical(ordered.segments, prepared.physical_image_base, page)})
  }
  if !prepared.section_start.is_empty() {
    let started = section_start.layout(resolution, chunks, machine, limits, kind, base, prepared, policy)?
    return Ok({...started, segments: placement.apply_physical(started.segments, prepared.physical_image_base, page)})
  }
  let thunked = thunk_layout.place(chunks, resolution, machine)?
  chunks = thunked.chunks
  var template_align = 0
  var first_thread_local = -1
  for index, chunk in chunks {
    if rank(chunk.kind, chunk.flags) == NOT_LOADED { continue }
    if !is_tls(chunk.flags) { continue }
    if first_thread_local < 0 { first_thread_local = index }
    if chunk.align > template_align { template_align = chunk.align }
  }
  # The template starts at its own alignment, so that each thread's copy can be aligned the same way.
  if first_thread_local >= 0 { chunks[first_thread_local].align = template_align }
  let relro_enabled = ordered and policy.relro and !policy.omagic and !policy.nmagic
  chunks = with_relro_padding(chunks, relro_enabled, bind_now)
  let base_chunks = chunks
  var headers = if policy.binary { 0 } else { HEADER_SIZE }
  var placed = place_layout(base_chunks, resolution, limits, policy, base, headers, relro_enabled, bind_now, first_thread_local)?
  if !policy.binary {
    var rounds = 0
    while rounds < 32 {
      let wanted = HEADER_SIZE + PROGRAM_HEADER_SIZE * placed.segments.len()
      if wanted == headers { break }
      headers = wanted
      placed = place_layout(base_chunks, resolution, limits, policy, base, headers, relro_enabled, bind_now, first_thread_local)?
      rounds += 1
    }
  }
  let physical = placement.apply_physical(placed.segments, prepared.physical_image_base, page)
  Ok(plan.Layout(chunks: placed.chunks, segments: physical, addresses: placed.addresses, file_size: placed.file_size, positions: placed.positions, thunks: thunk_layout.finish(thunked, placed.chunks)?, ehdr_address: base, phdr_address: base + HEADER_SIZE, phdr_offset: HEADER_SIZE))
}

type Edges = {start: Int, end: Int}

pure edges(layout: plan.Layout, name: Str) -> Result[Edges, failure.LinkError] {
  let named = layout.chunks |> where .name == name
  if named.is_empty() { return Err(failure.unsupported(f"boundary symbol for section {name}, which is not in the output")) }
  let last = named[named.len() - 1]
  Ok(Edges(start: named[0].address, end: last.address + last.size))
}

# The segment that holds the file header: the first loadable one.
pure image_start(layout: plan.Layout) -> plan.Segment {
  let loads = layout.segments |> where .kind == abi.PT_LOAD
  loads[0]
}

# The end of the last chunk that has every flag in required and, when contents is set, file contents. With none, the end of the headers.
pure image_edge(layout: plan.Layout, required: Int, contents: Bool) -> Int {
  let headers = image_start(layout)
  var edge = if layout.ordered { 0 } else { headers.address + headers.memory_size }
  for chunk in layout.chunks {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 or chunk.flags.word_and(required) != required or (contents and chunk.kind == abi.SHT_NOBITS) or is_tbss(chunk.kind, chunk.flags) { continue }
    if chunk.address + chunk.size > edge { edge = chunk.address + chunk.size }
  }
  edge
}

# The first zero-filled chunk's address; with none, where the contents end.
pure bss_start(layout: plan.Layout) -> Int {
  let zero = [chunk for chunk in layout.chunks if chunk.kind == abi.SHT_NOBITS and !is_tbss(chunk.kind, chunk.flags)]
  if zero.is_empty() { image_edge(layout, 0, true) } else { zero[0].address }
}

pure tls_block_start(layout: plan.Layout) -> Result[Int, failure.LinkError] {
  for segment in layout.segments {
    if segment.kind == abi.PT_TLS { return Ok(segment.address) }
  }
  Err(failure.unsupported("thread-local module base in an output without thread-local data"))
}

pure section_address(resolution: plan.Resolution, layout: plan.Layout, owner: Int, index: Int, name: Str, value: Int, in_file: Bool) -> Result[Int, failure.LinkError] {
  var base = layout.addresses[owner][index]
  if base == null and in_file { base = layout.positions[owner][index] }
  let unit = resolution.objects[owner]
  if base == null {
    if unit.sections[index].name == ".eh_frame" {
      return Err(failure.unsupported(f"{unit.name}: symbol referring to .eh_frame is not supported: {name}"))
    }
    return Err(failure.unsupported(f"{unit.name}: symbol {name} in section {unit.sections[index].name}, which is not loaded"))
  }
  Ok(base + value)
}

## The run-time address of a defined symbol.
export pure symbol_address(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Result[Int, failure.LinkError] {
  address_of(resolution, layout, site, false)
}

## Like symbol_address, and a symbol in a section that is in the file but not in memory has its offset in that section.
## Only the relocations of such sections may use it.
export pure symbol_in_file(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site) -> Result[Int, failure.LinkError] {
  address_of(resolution, layout, site, true)
}

## The address a place gives in a finished layout. An InSection place names no object and is refused.
export pure place_address(layout: plan.Layout, place: object.Place, value: Int) -> Result[Int, failure.LinkError] {
  match place {
    object.Absolute => Ok(value)
    object.InObject(owner, index) => {
      let base = layout.addresses[owner][index]
      if base == null { return Err(failure.malformed("<linker>", f"symbol in section {index}, which is not loaded")) }
      Ok((base ?? 0) + value)
    }
    object.InSection(_) => Err(failure.malformed("<linker>", "a section place needs its object"))
    object.Undefined => Ok(0)
    object.Common => Err(failure.unsupported("common symbol used as a definition"))
    object.ChunkStart(name) => Ok(edges(layout, name)?.start)
    object.ChunkEnd(name) => Ok(edges(layout, name)?.end)
    object.ChunkSize(name) => {
      let found = edges(layout, name)?
      Ok(found.end - found.start)
    }
    object.ImageStart => Ok(image_start(layout).address)
    object.ImageEnd => Ok(image_edge(layout, 0, false))
    object.TextEnd => Ok(image_edge(layout, abi.SHF_EXECINSTR, false))
    object.DataEnd => Ok(image_edge(layout, 0, true))
    object.BssStart => Ok(bss_start(layout))
    object.OrderSymbol(name) => placement.order_symbol(layout, name)
    object.PhysChunkStart(name) => {
      let found = edges(layout, name)?
      Ok(placement.physical_address(layout, found.start))
    }
    object.PhysChunkEnd(name) => {
      let found = edges(layout, name)?
      Ok(placement.physical_address(layout, found.start) + (found.end - found.start))
    }
    object.TlsBlockStart => tls_block_start(layout)
  }
}

pure address_of(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site, in_file: Bool) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[site.object]
  let table = unit.symbols
  let index = site.symbol
  let name = table.names[index]
  let value = table.values[index]
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[index]
    return section_address(resolution, layout, site.object, section, name, value, in_file)
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return section_address(resolution, layout, owner, section, name, value, in_file)
  }
  if tag == object.PLACE_ABSOLUTE { return Ok(value) }
  if tag == object.PLACE_UNDEFINED { return Ok(0) }
  if tag == object.PLACE_COMMON { return Err(failure.unsupported(f"{unit.name}: common symbol {name} used as a definition")) }
  if tag == object.PLACE_CHUNK_START {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    return Ok(edges(layout, chunk)?.start)
  }
  if tag == object.PLACE_CHUNK_END {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    return Ok(edges(layout, chunk)?.end)
  }
  if tag == object.PLACE_CHUNK_SIZE {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    let found = edges(layout, chunk)?
    return Ok(found.end - found.start)
  }
  if tag == object.PLACE_IMAGE_START {
    if layout.ordered { return Ok(layout.ehdr_address) }
    return Ok(image_start(layout).address)
  }
  if tag == object.PLACE_IMAGE_END { return Ok(image_edge(layout, 0, false)) }
  if tag == object.PLACE_TEXT_END { return Ok(image_edge(layout, abi.SHF_EXECINSTR, false)) }
  if tag == object.PLACE_DATA_END { return Ok(image_edge(layout, 0, true)) }
  if tag == object.PLACE_BSS_START { return Ok(bss_start(layout)) }
  if tag == object.PLACE_ORDER_SYMBOL {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    return placement.order_symbol(layout, chunk)
  }
  if tag == object.PLACE_PHYS_CHUNK_START {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    let found = edges(layout, chunk)?
    return Ok(placement.physical_address(layout, found.start))
  }
  if tag == object.PLACE_PHYS_CHUNK_END {
    let labels = table.labels
    let chunk = if labels != null { labels[index] } else { "" }
    let found = edges(layout, chunk)?
    return Ok(placement.physical_address(layout, found.start) + (found.end - found.start))
  }
  if tag == object.PLACE_TLS_BLOCK_START { return tls_block_start(layout) }
  Ok(0)
}
