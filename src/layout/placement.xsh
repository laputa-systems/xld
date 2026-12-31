##! Layout options that reshape output sections and the image: naming, discards, alignment, order, base addresses,
##! member shuffling, padding fill and physical load addresses. Donor: mold elf/passes.rs and elf/cmdline.rs.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.debug.words as w
use src.elf.names as elfn
use src.debug.xxh3
use src.layout.initfini
use src.layout.relro
use src.version.pattern

const IMAGE_BASE = 2097152
const IN_ORDER = request.InOrder
const SHUFFLE_EXCLUDED = [".init", ".fini", ".ctors", ".dtors", ".init_array", ".preinit_array", ".fini_array"]

## What the request asks layout to change.
export type Settings = {
  image_base: Int? = null,
  physical_image_base: Int? = null,
  ttext_segment: Int? = null,
  section_start: Map[Int] = {},
  section_align: Map[Int] = {},
  section_order: List[request.SectionOrder] = [],
  discard_sections: List[Str] = [],
  filler: Int? = null,
  shuffle: request.Shuffle = IN_ORDER,
  unique_globs: List[Str] = [],
  keep_text_section_prefix: Bool = false,
}

## Settings with the `--unique` patterns compiled.
export type Prepared = {
  image_base: Int? = null,
  physical_image_base: Int? = null,
  ttext_segment: Int? = null,
  section_start: Map[Int] = {},
  section_align: Map[Int] = {},
  section_order: List[request.SectionOrder] = [],
  discard_sections: List[Str] = [],
  filler: Int? = null,
  shuffle: request.Shuffle = IN_ORDER,
  unique: List[pattern.Glob] = [],
  keep_text_section_prefix: Bool = false,
}

## The layout-relevant fields of a request.
export pure settings_of(wanted: request.Request) -> Settings {
  Settings(
    image_base: wanted.image_base,
    physical_image_base: wanted.physical_image_base,
    ttext_segment: wanted.ttext_segment,
    section_start: wanted.section_start,
    section_align: wanted.section_align,
    section_order: wanted.section_order,
    discard_sections: wanted.discard_sections,
    filler: wanted.filler,
    shuffle: wanted.shuffle_sections,
    unique_globs: wanted.unique_globs,
    keep_text_section_prefix: wanted.z_keep_text_section_prefix,
  )
}

## Compiles the patterns; an invalid one is refused as the donor refuses it.
export pure prepare(settings: Settings) -> Result[Prepared, failure.LinkError] {
  var compiled: List[pattern.Glob] = []
  for text in settings.unique_globs {
    match pattern.compile(text) {
      Ok(glob) => compiled += [glob]
      Err(_) => { return Err(failure.LinkError.Usage(message: f"-unique: invalid glob pattern: {text}")) }
    }
  }
  Ok(Prepared(
    image_base: settings.image_base,
    physical_image_base: settings.physical_image_base,
    ttext_segment: settings.ttext_segment,
    section_start: settings.section_start,
    section_align: settings.section_align,
    section_order: settings.section_order,
    discard_sections: settings.discard_sections,
    filler: settings.filler,
    shuffle: settings.shuffle,
    unique: compiled,
    keep_text_section_prefix: settings.keep_text_section_prefix,
  ))
}

## Rounds down to a multiple of a power of two.
export pure align_down(value: Int, align: Int) -> Int {
  if align <= 1 { value } else { value.word_and(0 - align) }
}

## Rounds up to a multiple of a power of two.
export pure rounded(value: Int, align: Int) -> Int {
  if align <= 1 { value } else { w.add(value, align - 1).word_and(0 - align) }
}

## The smallest offset at least value and congruent to skew modulo align.
export pure align_with_skew(value: Int, align: Int, skew: Int) -> Int {
  if align <= 1 { value } else { w.add(value, w.sub(skew, value).word_and(align - 1)) }
}

## Text in the donor's 0x lowercase hexadecimal form.
export pure hex(value: Int) -> Str {
  w.hex(value)
}

const SHT_LOOS = 1610612736
const SHT_HIOS = 1879048191
const SHT_LOUSER = 2147483648
const SHT_HIUSER = 4294967295
const SHT_X86_64_UNWIND = 1879048193
const SHF_OS_NONCONFORMING = 256

## Whether the donor's input reader knows a section type: the base types, the OS-specific range
## without SHF_OS_NONCONFORMING, the non-ALLOC user range and the machine-specific types.
export pure known_section_type(kind: Int, flags: Int, machine: request.Machine) -> Bool {
  if kind in [abi.SHT_NULL, abi.SHT_PROGBITS, abi.SHT_SYMTAB, abi.SHT_STRTAB, abi.SHT_RELA, abi.SHT_NOTE, abi.SHT_NOBITS, abi.SHT_INIT_ARRAY, abi.SHT_FINI_ARRAY, abi.SHT_PREINIT_ARRAY, abi.SHT_GROUP, abi.SHT_SYMTAB_SHNDX] { return true }
  if kind >= SHT_LOUSER and kind <= SHT_HIUSER and flags.word_and(abi.SHF_ALLOC) == 0 { return true }
  if kind >= SHT_LOOS and kind <= SHT_HIOS and flags.word_and(SHF_OS_NONCONFORMING) == 0 { return true }
  if machine is request.Amd64 and kind == SHT_X86_64_UNWIND { return true }
  if machine is request.Arm64 and kind == abi.SHT_AARCH64_ATTRIBUTES { return true }
  false
}

## Rejects an input section whose type the donor does not know, as its input reader does.
export pure validate_sections(objects: List[object.Object], machine: request.Machine, discarded_names: List[Str]) -> Result[Unit, failure.LinkError] {
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.name in discarded_names { continue }
      if !known_section_type(section.kind, section.flags, machine) {
        return Err(failure.unsupported(f"{unit.name}: {section.name}: unsupported section type: {hex(section.kind)}"))
      }
    }
  }
  Ok(())
}

## True when --discard-section names this input section.
export pure discarded(prepared: Prepared, name: Str) -> Bool {
  name in prepared.discard_sections
}

## True when --unique matches the section name, keeping it from merging into a prefix's section.
export pure unique_name(prepared: Prepared, name: Str) -> Bool {
  for glob in prepared.unique {
    if pattern.matches(glob, name) { return true }
  }
  false
}

## The stem that -z keep-text-section-prefix keeps hot, unknown and unlikely text sections in, or null.
export pure text_prefix_name(prepared: Prepared, name: Str) -> Str? {
  if !prepared.keep_text_section_prefix { return null }
  for prefix in [".text.hot.", ".text.unknown.", ".text.unlikely."] {
    let stem = prefix[..prefix.byte_len() - 1]
    if name == stem or name.starts_with(prefix) { return stem }
  }
  null
}

## Applies --section-align to output sections.
export pure section_aligned(chunks: List[plan.Chunk], prepared: Prepared) -> List[plan.Chunk] {
  if prepared.section_align.is_empty() { return chunks }
  var result: List[plan.Chunk] = []
  for chunk in chunks {
    match prepared.section_align.get(chunk.name) {
      Ok(align) => result += [{...chunk, align: align}]
      Err(_) => result += [chunk]
    }
  }
  result
}

pure reversed(items: List[plan.Piece]) -> List[plan.Piece] {
  var out: List[plan.Piece] = []
  for index in range(items.len()) {
    out += [items[items.len() - 1 - index]]
  }
  out
}

# Sequential member layout, as gather does before members are reordered.
pure relaid(chunk: plan.Chunk, objects: List[object.Object], pieces: List[plan.Piece]) -> plan.Chunk {
  if pieces.is_empty() { return {...chunk, pieces: pieces} }
  var cursor = 0
  var out: List[plan.Piece] = []
  for piece in pieces {
    let section = objects[piece.object].sections[piece.section]
    let align = if section.align < 1 { 1 } else { section.align }
    let at = rounded(cursor, align)
    out += [{...piece, offset: at}]
    cursor = at + section.size
  }
  {...chunk, size: cursor, pieces: out}
}

pure unsigned_mod(value: Int, divisor: Int) -> Int {
  if divisor <= 0 { return 0 }
  if value >= 0 { return value % divisor }
  let high = value.word_shr(32)
  let low = value.word_and(4294967295)
  let part = (high % divisor) * (4294967296 % divisor) % divisor
  (part + low % divisor) % divisor
}

pure next_random(seed: Int) -> Int {
  let first = seed.word_xor(seed.word_shl(13))
  let second = first.word_xor(first.word_shr(7))
  second.word_xor(second.word_shl(17))
}

pure shuffled_order(pieces: List[plan.Piece], seed: Int) -> List[plan.Piece] {
  if pieces.is_empty() { return pieces }
  var out = pieces
  var state = seed
  for index in range(out.len() - 1) {
    state = next_random(state)
    let span = out.len() - index
    let target = index + unsigned_mod(state, span)
    let held = out[index]
    out[index] = out[target]
    out[target] = held
  }
  out
}

pure eligible(chunk: plan.Chunk) -> Bool {
  chunk.flags.word_and(abi.SHF_ALLOC) != 0 and chunk.name not in SHUFFLE_EXCLUDED
}

pure reordered(chunk: plan.Chunk, objects: List[object.Object], prepared: Prepared) -> plan.Chunk {
  if !eligible(chunk) { return chunk }
  match prepared.shuffle {
    request.InOrder => chunk
    request.Reversed => relaid(chunk, objects, reversed(chunk.pieces))
    request.ShuffledSeed(seed) => {
      let section_seed = w.add(seed, xxh3.of(elfn.encode(chunk.name)))
      relaid(chunk, objects, shuffled_order(chunk.pieces, section_seed))
    }
    request.ShuffledRandomly => relaid(chunk, objects, shuffled_order(chunk.pieces, xxh3.of(elfn.encode(chunk.name))))
  }
}

## Orders array members by priority, and members of other allocated output sections by --shuffle-sections or
## --reverse-sections. A reversed array is reversed before its priority sort, so equal priorities reverse too.
export pure ordered_members(chunks: List[plan.Chunk], objects: List[object.Object], prepared: Prepared) -> List[plan.Chunk] {
  var result: List[plan.Chunk] = []
  for chunk in chunks {
    var current = chunk
    if initfini.kind_of(chunk.name) != 0 {
      if prepared.shuffle is request.Reversed { current = {...current, pieces: reversed(current.pieces)} }
      current = initfini.ordered(current, objects)
    } else {
      current = reordered(current, objects, prepared)
    }
    result += [current]
  }
  result
}

## The base address of the image: -Ttext-segment rounded down, else 0 for a position-independent output, else
## --image-base, else the donor's default. It must be a multiple of the page size.
export pure base_address(prepared: Prepared, kind: request.OutputKind, page: Int) -> Result[Int, failure.LinkError] {
  let pie = relro.position_independent(kind)
  var base = IMAGE_BASE
  if let segment = prepared.ttext_segment {
    base = align_down(segment, page)
  } else if pie {
    base = 0
  } else if let asked = prepared.image_base {
    base = asked
  }
  if base % page != 0 {
    return Err(failure.LinkError.Usage(message: "-image-base must be a multiple of -max-page-size"))
  }
  Ok(base)
}

## Applies --physical-image-base to the loadable segments, as the donor packs ROM addresses around gaps narrower than
## two pages.
export pure apply_physical(segments: List[plan.Segment], base: Int?, page: Int) -> List[plan.Segment] {
  if base == null { return segments }
  let asked = base ?? 0
  var indices: List[Int] = []
  for index, segment in segments {
    if segment.kind == abi.PT_LOAD { indices += [index] }
  }
  if indices.is_empty() { return segments }
  var result = segments
  let first = indices[0]
  var address = asked
  var in_sync = result[first].address == address
  result[first].physical = address
  address += result[first].memory_size
  for position in range(1, indices.len()) {
    let index = indices[position]
    let segment = result[index]
    if in_sync and address <= segment.address and segment.address < address + page * 2 {
      result[index].physical = segment.address
      address = segment.address + segment.memory_size
    } else {
      in_sync = false
      result[index].physical = address
      address += segment.memory_size
    }
  }
  result
}

## The address named by a --section-order symbol.
export pure order_symbol(layout: plan.Layout, name: Str) -> Result[Int, failure.LinkError] {
  match layout.order_symbols.get(name) {
    Ok(found) => Ok(found)
    Err(_) => Err(failure.LinkError.Usage(message: f"--section-order: symbol {name} has no address"))
  }
}

## The physical address of a loaded virtual address, or 0 when no loadable segment covers it.
export pure physical_address(layout: plan.Layout, address: Int) -> Int {
  for segment in layout.segments {
    if segment.kind != abi.PT_LOAD { continue }
    if segment.address <= address and address < segment.address + segment.memory_size {
      let base = segment.physical ?? segment.address
      return base + (address - segment.address)
    }
  }
  0
}

## The donor's overlap check for --section-start: adjacent loadable sections in address order must not overlap.
export pure check_overlaps(chunks: List[plan.Chunk]) -> Result[Unit, failure.LinkError] {
  let loadable = [chunk for chunk in chunks if chunk.flags.word_and(abi.SHF_ALLOC) != 0 and !(chunk.kind == abi.SHT_NOBITS and chunk.flags.word_and(abi.SHF_TLS) != 0) and chunk.size != 0]
  var sorted = loadable |> sort-by { |chunk| chunk.address }
  if sorted.len() < 2 { return Ok(()) }
  for index in range(sorted.len() - 1) {
    let first = sorted[index]
    let second = sorted[index + 1]
    let end = first.address + first.size
    if second.address < end {
      return Err(failure.LinkError.Usage(message: f"section {first.name} [{hex(first.address)}, {hex(end)}) overlaps section {second.name} [{hex(second.address)}, {hex(second.address + second.size)})"))
    }
  }
  Ok(())
}

## One loadable region for segment grouping: an output section or a virtual header chunk.
export type LoadItem = {name: Str, kind: Int, address: Int, offset: Int, size: Int, align: Int, flags: Int}

## Builds PT_LOAD from loadable regions sorted by address. Consecutive regions share a segment only while their
## permissions and address-offset difference agree, and a NOBITS region must end one. Donor: create_phdr in
## mold elf/chunks/mod.rs.
export pure load_segments(items: List[LoadItem], page: Int) -> List[plan.Segment] {
  var segments: List[plan.Segment] = []
  var index = 0
  while index < items.len() {
    let first = items[index]
    index += 1
    let first_nobits = first.kind == abi.SHT_NOBITS
    var segment = plan.Segment(
      kind: abi.PT_LOAD,
      flags: first.flags,
      offset: if first_nobits { first.address % page } else { first.offset },
      address: first.address,
      file_size: if first_nobits { 0 } else { first.size },
      memory_size: first.size,
      align: if first.align > page { first.align } else { page },
    )
    var base = segment.address - segment.offset
    if first_nobits { base = segment.address - (segment.address % page) }
    var previous = first
    while index < items.len() and items[index].flags == first.flags {
      let current = items[index]
      let current_nobits = current.kind == abi.SHT_NOBITS
      if current_nobits {
        let step = if current.align < 1 { 1 } else { current.align }
        if base % step != 0 { break }
      } else if previous.kind == abi.SHT_NOBITS or current.address - current.offset != base {
        break
      }
      if current.align > segment.align { segment.align = current.align }
      segment.memory_size = current.address + current.size - segment.address
      if !current_nobits { segment.file_size = segment.memory_size }
      previous = current
      index += 1
    }
    segments += [segment]
  }
  segments
}

