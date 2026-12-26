##! Section contents that depend on the final layout, computed when the image is written: .eh_frame_hdr, .dynsym,
##! .plt, .got.plt and .rela.plt.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.dynamic.plt as pltcode
use src.elf.fields
use src.emit.pack
use src.layout.arrange
use src.layout.tls as thread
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

# The address of the loaded output section named name.
pure section_address(layout: plan.Layout, name: Str) -> Result[Int, failure.LinkError] {
  for chunk in layout.chunks {
    if chunk.name == name { return Ok(chunk.address) }
  }
  Err(failure.malformed(LINKER, f"no {name} section in the output"))
}

# The section header index of every input section in the output, keyed by "object section".
pure place_indices(layout: plan.Layout) -> Map[Int] {
  var found: Map[Int] = {}
  for position, chunk in layout.chunks {
    for piece in chunk.pieces { found[f"{piece.object} {piece.section}"] = position + 1 }
  }
  found
}

pure site_index(resolution: plan.Resolution, places: Map[Int], site: plan.Site) -> Result[Int, failure.LinkError] {
  let symbol = resolution.objects[site.object].symbols[site.symbol]
  match symbol.place {
    object.InSection(section) => match places.get(f"{site.object} {section}") {
      Ok(index) => Ok(index)
      Err(_) => Err(failure.malformed(LINKER, "a dynamic symbol's section is not in the output"))
    }
    object.InObject(owner, section) => match places.get(f"{owner} {section}") {
      Ok(index) => Ok(index)
      Err(_) => Err(failure.malformed(LINKER, "a dynamic symbol's section is not in the output"))
    }
    object.Absolute => Ok(abi.SHN_ABS)
    else => Ok(0)
  }
}

pure ordered_by_offset(entries: List[object.Relocation]) -> Bool {
  var previous = -1
  for entry in entries {
    if entry.offset < previous { return false }
    previous = entry.offset
  }
  true
}

# .dynsym: the template has every field but the value and the section index of each defined symbol. Their fill
# relocations, placed at each entry's value field, name the symbol.
pure dynsym_table(resolution: plan.Resolution, layout: plan.Layout, owner: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[owner]
  let data = unit.sections[section_index].data
  let places = place_indices(layout)
  var parts: List[Bytes] = []
  var cursor = 0
  let fills = unit.relocations[section_index]
  let ordering = if ordered_by_offset(fills) { fills } else { fills |> sort-by .offset }
  for entry in ordering {
    if entry.offset < 8 or (entry.offset - 8) % 24 != 0 { return Err(failure.malformed(LINKER, ".dynsym fill outside a symbol's value field")) }
    let site = symbols.definition(resolution, owner, entry.symbol)?
    if site == null { return Err(failure.malformed(LINKER, "a defined dynamic symbol has no definition")) }
    let found = site ?? plan.Site(object: 0, symbol: 0)
    let known = resolution.objects[found.object].symbols[found.symbol]
    let info = data.byte_at(entry.offset - 8 + 4) ?? 0
    let thread_local = info % 16 == abi.STT_TLS or known.kind == abi.STT_TLS
    var canonical = false
    if resolution.objects[found.object].name == LINKER {
      match known.place {
        object.InSection(index) => if resolution.objects[found.object].sections[index].name == ".plt" { canonical = true }
        else => ()
      }
    }
    var simple = false
    var index = 0
    var address = 0
    if !thread_local and !canonical {
      match known.place {
        object.InSection(section) => {
          let base = layout.addresses[found.object][section]
          if base != null {
            match places.get(f"{found.object} {section}") {
              Ok(section_index) => { index = section_index; address = (base ?? 0) + known.value; simple = true }
              Err(_) => ()
            }
          }
        }
        object.InObject(sec_owner, section) => {
          let base = layout.addresses[sec_owner][section]
          if base != null {
            match places.get(f"{sec_owner} {section}") {
              Ok(section_index) => { index = section_index; address = (base ?? 0) + known.value; simple = true }
              Err(_) => ()
            }
          }
        }
        else => ()
      }
    }
    if !simple {
      let template = thread.segment(layout)
      if thread_local and template == null { return Err(failure.malformed(LINKER, "a thread-local dynamic symbol in an output without thread-local data")) }
      address = if thread_local and template != null { arrange.symbol_address(resolution, layout, found)? - thread.block_start(template) } else { arrange.symbol_address(resolution, layout, found)? }
      index = if canonical { 0 } else { site_index(resolution, places, found)? }
    }
    let start = (entry.offset - 8) / 24 * 24 + 6
    if start < cursor or start + 10 > data.len() { return Err(failure.malformed(LINKER, ".dynsym entry lies outside the table")) }
    parts += [data.slice(cursor, length: start - cursor), pack.field(index, 2)?, pack.word(address)]
    cursor = start + 10
  }
  parts += [data.slice(cursor)]
  Ok(bytes.concat(parts))
}

# .got.plt: the .dynamic address, two zero words, then one .plt address per lazy entry.
pure got_plt_table(resolution: plan.Resolution, layout: plan.Layout, owner: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let size = resolution.objects[owner].sections[section_index].size
  let count = if size <= pltcode.GOT_PLT_HEADER_SIZE { 0 } else { (size - pltcode.GOT_PLT_HEADER_SIZE) / pltcode.WORD_SIZE }
  let dynamic_address = section_address(layout, ".dynamic")?
  var plt_address = 0
  match section_address(layout, ".plt") {
    Ok(address) => plt_address = address
    Err(_) => ()
  }
  pltcode.got_plt(dynamic_address, plt_address, count)
}

# .rela.plt: each r_offset names the .got.plt word of its entry; the template holds r_info and r_addend.
pure rela_plt_table(resolution: plan.Resolution, layout: plan.Layout, owner: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[owner]
  let section = unit.sections[section_index]
  if section.size % 24 != 0 or section.data.len() != section.size { return Err(failure.malformed(LINKER, ".rela.plt size does not match its entries")) }
  let count = section.size / 24
  let gotplt_address = section_address(layout, ".got.plt")?
  var parts: List[Bytes] = []
  for index in range(count) {
    let at = index * 24
    parts += [pack.word(gotplt_address + pltcode.slot_offset(index)), section.data.slice(at + 8, length: 16)]
  }
  Ok(bytes.concat(parts))
}

# .plt: the header and each entry, from the final addresses of .plt and .got.plt.
pure plt_table(resolution: plan.Resolution, layout: plan.Layout, owner: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[owner]
  let size = unit.sections[section_index].size
  let machine = unit.machine
  let plt_address = section_address(layout, ".plt")?
  let gotplt_address = section_address(layout, ".got.plt")?
  let stride = if unit.sections[section_index].entry_size > 0 { unit.sections[section_index].entry_size } else { pltcode.ENTRY_SIZE }
  let count = if size <= pltcode.HEADER_SIZE { 0 } else { (size - pltcode.HEADER_SIZE) / stride }
  var endbr_offsets: Map[Bool] = {}
  for symbol in unit.symbols {
    if symbol.bind == abi.STB_LOCAL or symbol.name.is_empty() { continue }
    match symbol.place {
      object.InSection(section) => if section == section_index and symbol.name in layout.plt_endbr { endbr_offsets[f"{symbol.value}"] = true }
      else => ()
    }
  }
  let built = bytes.concat([pltcode.header(machine, plt_address, gotplt_address)?, pltcode.entries(machine, plt_address, gotplt_address, count, stride, layout.plt_pac, layout.plt_bti, endbr_offsets)?])
  if built.len() != size { return Err(failure.malformed(LINKER, ".plt size does not match its entries")) }
  Ok(built)
}

## Whether a defined dynamic symbol lies in a section whose header index is past the 16-bit field. The dynamic symbol
## table has no extended section index table, so the donor refuses such an output when it writes .dynsym.
export pure dynsym_over_limit(resolution: plan.Resolution, layout: plan.Layout) -> Result[Bool, failure.LinkError] {
  let owner = resolution.objects.len() - 1
  if owner < 0 or resolution.objects[owner].name != LINKER { return Ok(false) }
  let unit = resolution.objects[owner]
  let places = place_indices(layout)
  for section_index, section in unit.sections {
    if section.name != ".dynsym" or section.kind == abi.SHT_NULL { continue }
    for entry in unit.relocations[section_index] {
      let site = symbols.definition(resolution, owner, entry.symbol)?
      if site == null { continue }
      let found = site ?? plan.Site(object: 0, symbol: 0)
      let known = resolution.objects[found.object].symbols[found.symbol]
      let index = match known.place {
        object.InSection(index) => places.get(f"{found.object} {index}") ?? 0
        object.InObject(sec_owner, index) => places.get(f"{sec_owner} {index}") ?? 0
        else => 0
      }
      if index >= abi.SHN_LORESERVE { return Ok(true) }
    }
    return Ok(false)
  }
  Ok(false)
}

## The contents of an input section whose bytes only the layout decides, or null for any other section.
export pure contents(resolution: plan.Resolution, layout: plan.Layout, piece: plan.Piece) -> Result[Bytes?, failure.LinkError] {
  let owner = resolution.objects.len() - 1
  if piece.object != owner or resolution.objects[owner].name != LINKER { return Ok(null) }
  let name = resolution.objects[owner].sections[piece.section].name
  if name == ehframe.HEADER_NAME { return Ok(table(resolution, layout, owner, piece.section)?) }
  if name == ".dynsym" { return Ok(dynsym_table(resolution, layout, owner, piece.section)?) }
  if name == ".plt" { return Ok(plt_table(resolution, layout, owner, piece.section)?) }
  if name == ".got.plt" { return Ok(got_plt_table(resolution, layout, owner, piece.section)?) }
  if name == ".rela.plt" { return Ok(rela_plt_table(resolution, layout, owner, piece.section)?) }
  Ok(null)
}
