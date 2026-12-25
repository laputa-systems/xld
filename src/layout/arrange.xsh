##! Assigns every loaded input section an output section, a file offset and an address.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.initfini
use src.layout.notes
use src.layout.relro
use src.layout.segments as segs
use src.layout.thunk_layout
use src.linker.buildid
use src.linker.ehframe
use src.linker.property

const IMAGE_BASE = 2097152
const HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const MERGED_NAMES = [".text", ".rodata", ".data", ".bss", ".tdata", ".tbss"]
# The section flags an ordinary output section takes from its inputs: write, alloc, exec and TLS.
const CHUNK_FLAGS = 1031
# A merged section of the linker's object keeps merge and strings too.
const MERGED_CHUNK_FLAGS = 1079
const DROPPED_NAMES = [".note.GNU-stack"]
const SHT_LLVM_ADDRSIG = 1879002115
const NOT_LOADED = 4

## Rounds value up to a power of two.
export pure align_up(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

# The smallest offset at least as large as offset that is congruent to skew modulo align.
pure align_with_skew(offset: Int, align: Int, skew: Int) -> Int {
  offset + (skew - offset).word_and(align - 1)
}

pure output_name(name: Str, kind: Int, keep_text_prefix: Bool) -> Str {
  let array = initfini.output_name(name, kind)
  if array != null { return array }
  if keep_text_prefix {
    for prefix in [".text.hot", ".text.unknown", ".text.unlikely"] {
      if name == prefix or name.starts_with(prefix + ".") { return prefix }
    }
  }
  if name == ".data.rel.ro" or name.starts_with(".data.rel.ro.") { return ".data.rel.ro" }
  for base in MERGED_NAMES {
    if name == base or name.starts_with(base + ".") { return base }
  }
  name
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
const SHT_GNU_HASH = 1879047926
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

pure admitted(unit: object.Object, section: object.Section) -> Result[Bool, failure.LinkError] {
  if section.kind == SHT_LLVM_ADDRSIG or section.kind == abi.SHT_AARCH64_ATTRIBUTES { return Ok(false) }
  if section.kind == abi.SHT_NULL or (section.size == 0 and unit.name == "<linker>" and section.name != ".relr.dyn") or section.kind == abi.SHT_SYMTAB or (section.kind == abi.SHT_STRTAB and !(unit.name == "<linker>" and section.name == ".dynstr")) or (section.kind == abi.SHT_RELA and !linker_table(unit, section)) { return Ok(false) }
  if section.flags.word_and(abi.SHF_EXCLUDE) != 0 or section.name in DROPPED_NAMES { return Ok(false) }
  # An identifier from an earlier link is not this output's.
  if section.name == buildid.SECTION and unit.name != "<linker>" { return Ok(false) }
  if section.name == property.SECTION and unit.name != "<linker>" { return Ok(false) }
  if section.flags.word_and(abi.SHF_ALLOC) == 0 {
    if section.kind != abi.SHT_PROGBITS or section.flags.word_and(abi.SHF_TLS) != 0 { return Err(failure.unsupported(f"{unit.name}: section {section.name} of type {section.kind} that is not loaded")) }
    return Ok(true)
  }
  if section.kind != abi.SHT_PROGBITS and section.kind != abi.SHT_NOBITS and section.kind != abi.SHT_NOTE and !linker_table(unit, section) and initfini.output_name(section.name, section.kind) == null and section.name != ".eh_frame" { return Err(failure.unsupported(f"{unit.name}: section {section.name} of type {section.kind}")) }
  Ok(true)
}

# Whether a writable section is read-only once the program is relocated. Thread-local ones are: they are only a template.
pure in_region(chunk: plan.Chunk, bind_now: Bool) -> Bool {
  is_tls(chunk.flags) or relro.covers_with_plt(chunk.name, bind_now)
}

# Within a rank, a position-independent output puts the dynamic relocations first and the RELRO region before other data.
# Thread-local sections stay together at the start of the data either way.
pure sort_key(chunk: plan.Chunk, pie: Bool, bind_now: Bool) -> Int {
  let section_rank = rank(chunk.kind, chunk.flags)
  if !pie or section_rank == 1 { return section_rank * 16 + order(chunk.kind, chunk.flags) % 4 }
  if section_rank == 0 { return relro.leading(chunk.name) }
  if !is_tls(chunk.flags) and (section_rank == 2 or section_rank == 3) {
    if relro.covers_with_plt(chunk.name, bind_now) {
      if section_rank == 2 { return 34 + relro.order_with_plt(chunk.name, bind_now) }
      return 42
    }
    if section_rank == 2 { return 43 }
  }
  section_rank * 16 + order(chunk.kind, chunk.flags) % 4
}

pure gather(objects: List[object.Object], pie: Bool, bind_now: Bool, binary: Bool, keep_text_prefix: Bool = false) -> Result[List[plan.Chunk], failure.LinkError] {
  var chunks: List[plan.Chunk] = []
  var known: Map[Int] = {}
  for object_index, unit in objects {
    for section_index, section in unit.sections {
      if !admitted(unit, section)? { continue }
      if binary and section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let name = output_name(section.name, section.kind, keep_text_prefix)
      let section_rank = rank(section.kind, section.flags)
      let key = f"{section_rank} {name}"
      let merged = unit.name == "<linker>" and section.flags.word_and(abi.SHF_MERGE) != 0
      if key not in known {
        known[key] = chunks.len()
        let entry_size = if linker_table(unit, section) or merged { section.entry_size } else { 0 }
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
  let ordered = [initfini.ordered(chunk, objects) for chunk in chunks]
  Ok(ordered |> sort-by { |chunk| sort_key(chunk, pie, bind_now) })
}

# The PT_TLS segment: from the first thread-local chunk through the last. .tdata is its file contents, .tbss its tail.
pure template_segment(chunks: List[plan.Chunk]) -> plan.Segment {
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
  plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: first.offset, address: first.address, file_size: contents, memory_size: end - first.address, align: align)
}

## Lays out an output. Segments with different permissions never share a page. Thread-local sections form a PT_TLS segment
## inside the data segment. A position-independent output has base address 0, and its RELRO region (see
## src/layout/relro.xsh) comes first among the writable sections and ends on a page boundary.
export pure arrange(resolution: plan.Resolution, machine: request.Machine, limits: request.Limits, kind: request.OutputKind = request.Static, bind_now: Bool = false, options: segs.Options = segs.Options(), section_starts: Map[Int] = {}) -> Result[plan.Layout, failure.LinkError] {
  let policy = segs.policy(machine, options)?
  let page = policy.page
  let pie = relro.position_independent(kind)
  let ordered = pie or kind == request.Exec
  let base = if pie { 0 } else { IMAGE_BASE }
  if base % page != 0 { return Err(failure.LinkError.Usage(message: "-image-base must be a multiple of -max-page-size")) }
  var chunks = gather(resolution.objects, ordered, bind_now, policy.binary, policy.keep_text_prefix)?
  let thunked = thunk_layout.place(chunks, resolution, machine)?
  chunks = thunked.chunks
  segs.check(chunks, policy)?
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
  let table = chunks |> where .name == ehframe.HEADER_NAME
  let has_property = chunks |> any { |chunk| chunk.name == property.SECTION }
  let has_dynamic = chunks |> any { |chunk| chunk.name == ".dynamic" }
  let has_interp = chunks |> any { |chunk| chunk.name == ".interp" }
  let has_openbsd = chunks |> any { |chunk| chunk.name == ".openbsd.randomdata" }
  let relro_enabled = ordered and policy.relro and !policy.omagic and !policy.nmagic
  let has_relro = relro_enabled and (chunks |> any { |chunk| (rank(chunk.kind, chunk.flags) == 2 or rank(chunk.kind, chunk.flags) == 3) and in_region(chunk, bind_now) and !is_tbss(chunk.kind, chunk.flags) })
  let phdr = pie or has_dynamic
  let header_flags = segs.header_flags(policy)
  var load_count = if policy.binary { 0 } else { 1 }
  if !policy.binary {
    var previous = header_flags
    for chunk in chunks {
      if rank(chunk.kind, chunk.flags) == NOT_LOADED { continue }
      let flags = segs.flags(chunk, policy)
      if flags != previous {
        load_count += 1
        previous = flags
      }
    }
  }
  let dynamic_segments = (if phdr { 1 } else { 0 }) + (if has_interp { 1 } else { 0 }) + (if has_dynamic { 1 } else { 0 }) + (if has_relro { 1 } else { 0 }) + (if has_openbsd { 1 } else { 0 })
  let extra = (if table.is_empty() { 1 } else { 2 }) + (if first_thread_local >= 0 { 1 } else { 0 }) + dynamic_segments
  let segment_count = if policy.binary { 0 } else { load_count + extra + notes.segments(chunks, segs.note_flags(policy)).len() + (if has_property { 1 } else { 0 }) + policy.spare_program_headers }
  let headers = if policy.binary { 0 } else { HEADER_SIZE + PROGRAM_HEADER_SIZE * segment_count }
  var segments: List[plan.Segment] = if policy.binary { [] } else { [plan.Segment(kind: abi.PT_LOAD, flags: header_flags, offset: 0, address: base, file_size: headers, memory_size: headers, align: segs.header_align(policy))] }
  var addresses: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var positions: List[List[Int?]] = [[null for _ in unit.sections] for unit in resolution.objects]
  var offset = headers
  var address = base + headers
  var previous_flags: Int? = if policy.binary { null } else { header_flags }
  var relro_start: Int? = null
  var relro_offset = 0
  var relro_file_end = 0
  var relro_end: Int? = null
  for index in range(chunks.len()) {
    let chunk = chunks[index]
    let own_rank = rank(chunk.kind, chunk.flags)
    if own_rank == NOT_LOADED {
      # In the file after every loaded section, in no segment, at address 0.
      offset = align_up(offset, chunk.align)
      chunks[index].address = 0
      chunks[index].offset = offset
      for piece in chunk.pieces { positions[piece.object][piece.section] = piece.offset }
      offset += chunk.size
      if offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
      continue
    }
    let chunk_flags = segs.flags(chunk, policy)
    if chunk.align > page { return Err(failure.unsupported(f"section {chunk.name} with alignment {chunk.align}")) }
    var new_segment = false
    if previous_flags == null {
      previous_flags = chunk_flags
    } else if chunk_flags != (previous_flags ?? 0) {
      let moved = segs.advance(previous_flags ?? 0, chunk_flags, address, offset, policy)
      address = moved.address
      offset = moved.offset
      previous_flags = chunk_flags
      new_segment = true
    }
    let in_relro = relro_enabled and (own_rank == 2 or own_rank == 3) and in_region(chunk, bind_now) and !is_tbss(chunk.kind, chunk.flags)
    if relro_start != null and relro_end == null and !in_relro {
      # The first section after the region starts on a new page, so the pages of the region can be protected alone.
      let end = align_up(address, page)
      if own_rank != 3 { offset += end - address }
      address = end
      relro_end = end
    }
    let requested = section_starts.get(chunk.name) ?? null
    let start = if requested == null { align_up(address, chunk.align) } else { requested ?? 0 }
    let beyond = is_tbss(chunk.kind, chunk.flags)
    let file_chunk = own_rank != 3 and !beyond
    # A segment's file offset follows its address: start a zero-filled segment at start too, so later chunks in it
    # measure their bytes from the segment's start.
    if requested != null {
      if file_chunk or new_segment { offset = align_with_skew(offset, if chunk.align > page { chunk.align } else { page }, start) }
    } else if file_chunk or new_segment {
      offset += start - address
    }
    if new_segment and !file_chunk { address = start }
    if in_relro and relro_start == null and !beyond {
      relro_start = start
      relro_offset = offset
    }
    if !policy.binary {
      if new_segment {
        segments += [plan.Segment(kind: abi.PT_LOAD, flags: chunk_flags, offset: offset, address: start, file_size: 0, memory_size: 0, align: segs.initial_align(chunk, policy))]
      } else if policy.nmagic or policy.omagic {
        let last = segments.len() - 1
        if chunk.align > segments[last].align { segments[last].align = chunk.align }
      }
    }
    # The section after .tbss starts where .tdata ended: only the template, not the address space, has room for .tbss.
    if !beyond { address = start + chunk.size }
    chunks[index].address = start
    chunks[index].offset = offset
    for piece in chunk.pieces { addresses[piece.object][piece.section] = start + piece.offset }
    if own_rank != 3 and !beyond { offset += chunk.size }
    if in_relro and !beyond and chunk.kind != abi.SHT_NOBITS { relro_file_end = offset }
    if offset > limits.output_bytes { return Err(failure.LinkError.Limit(limit: "output_bytes", message: f"output exceeds {limits.output_bytes} bytes")) }
    if !policy.binary {
      let last = segments.len() - 1
      let written = offset - segments[last].offset
      segments[last].file_size = if written > 0 { written } else { 0 }
      segments[last].memory_size = address - segments[last].address
    }
  }
  if relro_start != null and relro_end == null {
    # Nothing follows the region, so the segment grows to the page boundary.
    address = align_up(address, page)
    relro_end = address
    if !policy.binary {
      let last = segments.len() - 1
      segments[last].memory_size = address - segments[last].address
    }
  }
  let dynamic = chunks |> where .name == ".dynamic"
  if !policy.binary {
    if phdr {
      let phdr_size = PROGRAM_HEADER_SIZE * segment_count
      segments = [plan.Segment(kind: abi.PT_PHDR, flags: abi.PF_R, offset: HEADER_SIZE, address: base + HEADER_SIZE, file_size: phdr_size, memory_size: phdr_size, align: 8)] + segments
    }
    if has_interp {
      let found = chunks |> where .name == ".interp"
      let interp = plan.Segment(kind: abi.PT_INTERP, flags: abi.PF_R, offset: found[0].offset, address: found[0].address, file_size: found[0].size, memory_size: found[0].size, align: 1)
      segments = [segments[0], interp] + segments[1..]
    }
    if !dynamic.is_empty() {
      segments += [plan.Segment(kind: abi.PT_DYNAMIC, flags: segs.flags(dynamic[0], policy), offset: dynamic[0].offset, address: dynamic[0].address, file_size: dynamic[0].size, memory_size: dynamic[0].size, align: 8)]
    }
    if first_thread_local >= 0 { segments += [template_segment(chunks)] }
    segments += notes.segments(chunks, segs.note_flags(policy))
    if !table.is_empty() {
      let found = chunks |> where .name == ehframe.HEADER_NAME
      segments += [plan.Segment(kind: abi.PT_GNU_EH_FRAME, flags: abi.PF_R, offset: found[0].offset, address: found[0].address, file_size: found[0].size, memory_size: found[0].size, align: 4)]
    }
    if has_property {
      let found = chunks |> where .name == property.SECTION
      segments += [plan.Segment(kind: abi.PT_GNU_PROPERTY, flags: abi.PF_R, offset: found[0].offset, address: found[0].address, file_size: found[0].size, memory_size: found[0].size, align: found[0].align)]
    }
    if relro_start != null and relro_end != null {
      let memory_size = relro_end - relro_start
      let file_size = if relro_file_end > relro_offset { relro_file_end - relro_offset } else { 0 }
      segments += [plan.Segment(kind: abi.PT_GNU_RELRO, flags: abi.PF_R, offset: relro_offset, address: relro_start, file_size: file_size, memory_size: memory_size, align: 1)]
    }
    if has_openbsd {
      let found = chunks |> where .name == ".openbsd.randomdata"
      segments += [plan.Segment(kind: abi.PT_OPENBSD_RANDOMIZE, flags: abi.PF_R + abi.PF_W, offset: found[0].offset, address: found[0].address, file_size: found[0].size, memory_size: found[0].size, align: found[0].align)]
    }
    segments += [segs.stack(policy)]
    segments += segs.spares(policy)
  }
  Ok(plan.Layout(chunks: chunks, segments: segments, addresses: addresses, file_size: offset, positions: positions, thunks: thunk_layout.finish(thunked, chunks)?))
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
  var edge = headers.address + headers.memory_size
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

pure section_address(resolution: plan.Resolution, layout: plan.Layout, owner: Int, index: Int, symbol: object.Symbol, in_file: Bool) -> Result[Int, failure.LinkError] {
  var base = layout.addresses[owner][index]
  if base == null and in_file { base = layout.positions[owner][index] }
  let unit = resolution.objects[owner]
  if base == null { return Err(failure.unsupported(f"{unit.name}: symbol {symbol.name} in section {unit.sections[index].name}, which is not loaded")) }
  Ok(base + symbol.value)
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
  }
}

pure address_of(resolution: plan.Resolution, layout: plan.Layout, site: plan.Site, in_file: Bool) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[site.object]
  let symbol = unit.symbols[site.symbol]
  match symbol.place {
    object.Absolute => Ok(symbol.value)
    object.InSection(index) => section_address(resolution, layout, site.object, index, symbol, in_file)
    object.InObject(owner, index) => section_address(resolution, layout, owner, index, symbol, in_file)
    object.Undefined => Ok(0)
    object.Common => Err(failure.unsupported(f"{unit.name}: common symbol {symbol.name} used as a definition"))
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
  }
}
