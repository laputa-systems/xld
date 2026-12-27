##! Merges the input .eh_frame sections into one and sizes .eh_frame_hdr.
##!
##! Records of functions in discarded sections are dropped, equal CIEs (same bytes, same relocations against the same
##! symbols) are kept once, and every FDE's CIE pointer is rewritten. The relocations of the kept records move with them
##! into the part. They name input symbols through symbols of the part: a local one is a symbol of the input's section
##! (InObject), a global one is a reference by name. .eh_frame_hdr is only sized here; src/emit/late.xsh fills it.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.request
use src.elf.fields
use src.emit.pack
use src.reloc.amd64
use src.reloc.arm64

## The section that holds the records.
export const SECTION_NAME = ".eh_frame"
## The section that holds the search table.
export const HEADER_NAME = ".eh_frame_hdr"
## The size of the table's fixed part.
export const HEADER_SIZE = 12
## The size of one (function, FDE) pair of the table.
export const PAIR_SIZE = 8

const SHT_X86_64_UNWIND = 1879048193
const LONG_RECORD = 4294967295
const WORD = 8
const PC_RELATIVE = 16

## One record of an .eh_frame section. offset and size cover the length field too. For an FDE, cie_offset is where its CIE
## starts. pointer_size is the width of an FDE's address range, which the CIE's encoding of FDE pointers decides.
export type Frame = {offset: Int, size: Int, is_cie: Bool, cie_offset: Int, pointer_size: Int}

# Skips one LEB128 value that starts at at and must end before end.
pure skip_leb(input: Str, data: Bytes, at: Int, end: Int) -> Result[Int, failure.LinkError] {
  var cursor = at
  while cursor < end {
    let byte = data.byte_at(cursor) ?? 0
    cursor += 1
    if byte.word_and(128) == 0 { return Ok(cursor) }
  }
  Err(failure.malformed(input, "a CIE ends inside a LEB128 value"))
}

# The width of a pointer in the DWARF exception header encoding enc.
pure encoded_size(input: Str, enc: Int) -> Result[Int, failure.LinkError] {
  let format = enc.word_and(15)
  if format == 0 or format == 4 or format == 12 { return Ok(WORD) }
  if format == 3 or format == 11 { return Ok(4) }
  Err(failure.unsupported(f"{input}: .eh_frame pointer encoding {enc}"))
}

# The width of the address range of the FDEs of the CIE in data[start..end], read from its augmentation.
pure fde_pointer_size(input: Str, data: Bytes, start: Int, end: Int) -> Result[Int, failure.LinkError] {
  if start + 10 > end { return Err(failure.malformed(input, f"the CIE at {start} is truncated")) }
  let version = data.byte_at(start + 8) ?? 0
  if version != 1 and version != 3 { return Err(failure.unsupported(f"{input}: .eh_frame CIE version {version}")) }
  let stop = data.find(b"\0", start: start + 9) ?? end
  if stop >= end { return Err(failure.malformed(input, f"the augmentation of the CIE at {start} has no end")) }
  let augmentation = data.slice(start + 9, length: stop - start - 9)
  # An empty augmentation means raw addresses.
  if augmentation.len() == 0 { return encoded_size(input, 0) }
  if augmentation.byte_at(0) != 122 { return Err(failure.unsupported(f"{input}: .eh_frame augmentation that does not start with z")) }
  var cursor = skip_leb(input, data, stop + 1, end)?
  cursor = skip_leb(input, data, cursor, end)?
  cursor = if version == 1 { cursor + 1 } else { skip_leb(input, data, cursor, end)? }
  cursor = skip_leb(input, data, cursor, end)?
  var enc = 0
  var found = false
  for position in range(1, augmentation.len()) {
    if found { continue }
    let letter = augmentation.byte_at(position) ?? 0
    if cursor >= end { return Err(failure.malformed(input, f"the augmentation data of the CIE at {start} is truncated")) }
    if letter == 82 {
      enc = data.byte_at(cursor) ?? 0
      found = true
    } else if letter == 76 {
      cursor += 1
    } else if letter == 80 {
      cursor += 1 + encoded_size(input, data.byte_at(cursor) ?? 0)?
    } else if letter != 83 and letter != 66 and letter != 71 {
      return Err(failure.unsupported(f"{input}: .eh_frame augmentation letter {letter}"))
    }
  }
  if enc.word_and(240) != 0 and enc.word_and(240) != PC_RELATIVE { return Err(failure.unsupported(f"{input}: .eh_frame FDE pointer encoding {enc}")) }
  encoded_size(input, enc)
}

## Splits one section into records. A zero length ends it; the 64-bit form, an unknown CIE and bytes after the last
## whole record are refused.
export pure frames(input: Str, data: Bytes) -> Result[List[Frame], failure.LinkError] {
  var found: List[Frame] = []
  var widths: Map[Int] = {}
  var at = 0
  var ended = false
  while at + 4 <= data.len() and !ended {
    let length = fields.u32(input, data, at)?
    if length == 0 {
      ended = true
      continue
    }
    if length == LONG_RECORD { return Err(failure.unsupported(f"{input}: 64-bit .eh_frame record")) }
    let end = at + 4 + length
    if length < 4 or end > data.len() { return Err(failure.malformed(input, f"the .eh_frame record at {at} is truncated")) }
    let id = fields.u32(input, data, at + 4)?
    if id == 0 {
      let width = fde_pointer_size(input, data, at, end)?
      widths[f"{at}"] = width
      found += [Frame(offset: at, size: length + 4, is_cie: true, cie_offset: 0, pointer_size: width)]
    } else {
      let target = at + 4 - id
      match widths.get(f"{target}") {
        Ok(width) => { found += [Frame(offset: at, size: length + 4, is_cie: false, cie_offset: target, pointer_size: width)] }
        Err(_) => { return Err(failure.malformed(input, f"the FDE at {at} points to no CIE")) }
      }
    }
    at = end
  }
  if !ended and at != data.len() { return Err(failure.malformed(input, f"{data.len() - at} bytes follow the last .eh_frame record")) }
  Ok(found)
}

## The input objects with their .eh_frame sections discarded, and the part that replaces them. The part's sections are
## .eh_frame and .eh_frame_hdr (when wanted), in that order, and exist only when an input has an .eh_frame.
export type Built = {objects: List[object.Object], part: linker.Part}

# A relocation of a record, with its offset from the record's start and its symbol as the input numbers it.
type Pending = {offset: Int, kind: Int, symbol: Int, addend: Int}

type Item = {data: Bytes, unit: Int, relocations: List[Pending], cie: Int}

pure width_of(machine: request.Machine, kind: Int) -> Int? {
  match machine {
    request.Amd64 => amd64.width(kind)
    request.Arm64 => arm64.width(kind)
  }
}

# What two relocations must share to be the same: the symbol, within its object only when it is local.
pure symbol_key(unit_index: Int, unit: object.Object, index: Int) -> Str {
  if index >= unit.first_global { f"g {unit.symbols.names[index]}" } else { f"l {unit_index} {index}" }
}

# Whether the function an FDE describes is still in the link.
pure is_live(unit: object.Object, index: Int) -> Bool {
  if index == 0 { return false }
  let table = unit.symbols
  let tag = object.symbol_place_tag(table, index)
  if tag != object.PLACE_IN_SECTION { return true }
  unit.sections[table.sections[index]].kind != abi.SHT_NULL
}

# The part's symbol for an input symbol: a symbol of the input's section, or a reference to a global by name.
pure reference(unit_index: Int, unit: object.Object, index: Int) -> object.Symbol {
  let table = unit.symbols
  if index >= unit.first_global {
    let bind = object.symbol_bind(table, index)
    return object.Symbol(name: table.names[index], value: 0, size: 0, bind: bind, kind: 0, visibility: 0, place: object.Undefined)
  }
  let tag = object.symbol_place_tag(table, index)
  var place = object.Undefined
  if tag == object.PLACE_IN_SECTION {
    place = object.InObject(unit_index, table.sections[index])
  } else {
    place = object.symbol_place(table, index)
  }
  object.Symbol(name: "", value: table.values[index], size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: place)
}

pure discarded(section: object.Section) -> object.Section {
  {...section, kind: abi.SHT_NULL, size: 0, data: b""}
}

# A symbol that points into a discarded .eh_frame section names the output .eh_frame's start or end when the donor
# maps it, as it maps those CRT and section symbols. Any other symbol stays in the discarded section; the donor refuses
# it only when something asks for its address.
pure frame_symbol(symbol: object.Symbol) -> object.Symbol? {
  let name = symbol.name
  if symbol.kind == abi.STT_SECTION or name.starts_with("__EH_FRAME_BEGIN__") or name.starts_with("__EH_FRAME_LIST__") or name.starts_with(".eh_frame_seg") or name == "$d" or name.starts_with("$d.") {
    return {...symbol, value: 0, place: object.ChunkStart(SECTION_NAME)}
  }
  if name.starts_with("__FRAME_END__") or name.starts_with("__EH_FRAME_LIST_END__") {
    return {...symbol, value: 0, place: object.ChunkEnd(SECTION_NAME)}
  }
  null
}

# Parses every .eh_frame section of every object into CIE classes and live FDEs.
type Found = {cies: List[Item], fdes: List[Item], objects: List[object.Object]}

pure scan(objects: List[object.Object], machine: request.Machine) -> Result[Found, failure.LinkError] {
  var cies: List[Item] = []
  var classes: Map[Int] = {}
  var fdes: List[Item] = []
  var rewritten = objects
  for unit_index, unit in objects {
    for section_index, section in unit.sections {
      if section.name != SECTION_NAME or section.kind == abi.SHT_NULL { continue }
      if section.kind != abi.SHT_PROGBITS and section.kind != SHT_X86_64_UNWIND { return Err(failure.unsupported(f"{unit.name}: .eh_frame of type {section.kind}")) }
      if section.data.len() != section.size { return Err(failure.malformed(unit.name, "the contents of .eh_frame are not as long as the section")) }
      let list = frames(unit.name, section.data)?
      let relocations = unit.relocations[section_index]
      let entry_offsets = relocations.offsets
      let entry_kinds = relocations.kinds
      let entry_symbols = relocations.symbols
      let entry_addends = relocations.addends
      let entry_count = object.relocation_count(relocations)
      let order = [index for index in range(entry_count)] |> sort-by { |index| entry_offsets[index] }
      let symbol_count = object.symbol_count(unit.symbols)
      var next = 0
      var own_classes: Map[Int] = {}
      for frame in list {
        let end = frame.offset + frame.size
        var pending: List[Pending] = []
        var keys: List[Str] = []
        while next < order.len() and entry_offsets[order[next]] < end {
          let entry_index = order[next]
          let offset = entry_offsets[entry_index]
          let kind_code = entry_kinds[entry_index]
          let symbol_index = entry_symbols[entry_index]
          let addend = entry_addends[entry_index]
          next += 1
          let width = width_of(machine, kind_code)
          if width == null { return Err(failure.unsupported(f"{unit.name}: relocation type {kind_code} in .eh_frame")) }
          if offset < frame.offset or offset + width > end { return Err(failure.malformed(unit.name, f"a relocation in .eh_frame at {offset} crosses a record")) }
          if symbol_index < 0 or symbol_index >= symbol_count { return Err(failure.malformed(unit.name, "a relocation in .eh_frame names no symbol")) }
          pending += [Pending(offset: offset - frame.offset, kind: kind_code, symbol: symbol_index, addend: addend)]
          keys += [f"{offset - frame.offset} {kind_code} {addend} {symbol_key(unit_index, unit, symbol_index)}"]
        }
        let data = section.data.slice(frame.offset, length: frame.size)
        if frame.is_cie {
          let key = f"{data.hex()} {keys.join(" ")}"
          let known = classes.get(key) ?? -1
          var class = known
          if known < 0 {
            class = cies.len()
            classes[key] = class
            cies += [Item(data: data, unit: unit_index, relocations: pending, cie: -1)]
          }
          own_classes[f"{frame.offset}"] = class
        } else {
          # An FDE without a relocation for its function, or for a function that is gone, is dead.
          if pending.is_empty() or pending[0].symbol == 0 { continue }
          if pending[0].offset != 8 { return Err(failure.malformed(unit.name, "the first relocation of an FDE is not at offset 8")) }
          if !is_live(unit, pending[0].symbol) { continue }
          let class = own_classes.get(f"{frame.cie_offset}") ?? -1
          if class < 0 { return Err(failure.malformed(unit.name, "an FDE points to no CIE")) }
          fdes += [Item(data: data, unit: unit_index, relocations: pending, cie: class)]
        }
      }
      if next < order.len() { return Err(failure.malformed(unit.name, f"a relocation in .eh_frame at {entry_offsets[order[next]]} lies after its last record")) }
      var sections = rewritten[unit_index].sections
      sections[section_index] = discarded(section)
      let symbol_table = rewritten[unit_index].symbols
      var symbol_edits: List[object.SymbolEdit] = []
      for symbol_index in range(object.symbol_count(symbol_table)) {
        let tag = object.symbol_place_tag(symbol_table, symbol_index)
        if tag != object.PLACE_IN_SECTION { continue }
        if symbol_table.sections[symbol_index] != section_index { continue }
        let symbol = object.symbol_at(symbol_table, symbol_index)
        let mapped = frame_symbol(symbol)
        if mapped != null { symbol_edits += [object.SymbolEdit(index: symbol_index, entry: mapped ?? symbol)] }
      }
      let symbols = object.update_symbols(symbol_table, symbol_edits)
      var updated_relocations = rewritten[unit_index].relocations
      updated_relocations[section_index] = object.empty_relocations()
      rewritten[unit_index] = {...rewritten[unit_index], sections: sections, symbols: symbols, relocations: updated_relocations}
    }
  }
  Ok(Found(cies: cies, fdes: fdes, objects: rewritten))
}

pure empty_part() -> linker.Part {
  linker.Part(sections: [], symbols: [], relocations: [])
}

## Merges the .eh_frame sections of objects. With hdr, the part also holds .eh_frame_hdr, sized for one pair per FDE.
export pure construct(objects: List[object.Object], machine: request.Machine, hdr: Bool) -> Result[Built, failure.LinkError] {
  var present = false
  for unit in objects {
    for section in unit.sections {
      if section.name == SECTION_NAME and section.kind != abi.SHT_NULL { present = true }
    }
  }
  if !present { return Ok(Built(objects: objects, part: empty_part())) }
  let found = scan(objects, machine)?

  var items = found.cies + found.fdes
  var offsets: List[Int] = []
  var cursor = 0
  for item in items {
    offsets += [cursor]
    cursor += item.data.len()
  }
  var symbols: List[object.Symbol] = []
  var ids: Map[Int] = {}
  var pieces: List[Bytes] = []
  var relocations: List[object.Relocation] = []
  for index, item in items {
    var data = item.data
    if item.cie >= 0 {
      # The CIE pointer counts back from its own field to the start of the CIE.
      data = bytes.concat([data.slice(0, length: 4), pack.field(offsets[index] + 4 - offsets[item.cie], 4)?, data.slice(8)])
    }
    pieces += [data]
    let unit = found.objects[item.unit]
    for entry in item.relocations {
      let key = symbol_key(item.unit, unit, entry.symbol)
      var id = ids.get(key) ?? -1
      if id < 0 {
        id = symbols.len()
        ids[key] = id
        symbols += [reference(item.unit, unit, entry.symbol)]
      }
      relocations += [object.Relocation(offset: offsets[index] + entry.offset, kind: entry.kind, symbol: id, addend: entry.addend)]
    }
  }
  pieces += [pack.padding(4)?]
  let merged = bytes.concat(pieces)
  var sections = [object.Section(name: SECTION_NAME, kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: WORD, entry_size: 0, size: merged.len(), link: 0, info: 0, data: merged)]
  var applying = [relocations]
  if hdr {
    let size = HEADER_SIZE + PAIR_SIZE * found.fdes.len()
    sections += [object.Section(name: HEADER_NAME, kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 4, entry_size: 0, size: size, link: 0, info: 0, data: pack.padding(size)?)]
    applying += [[]]
  }
  Ok(Built(objects: found.objects, part: linker.Part(sections: sections, symbols: symbols, relocations: applying)))
}
