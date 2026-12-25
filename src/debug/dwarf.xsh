##! DWARF unit headers, type unit names and compilation unit address ranges, as the donor reads them.
##! Donor: mold elf/gdb_index.rs.

use src.contracts.failure
use src.debug.reader
use src.debug.words as w
use src.debug.xxh3

## A public name read from a debug section, its 56-bit XXH3 hash and GNU kind.
export type NameRecord = {hash: Int, kind: Int, name: Bytes}

## One live `.debug_info` contribution of an input object.
export type DebugInfoInput = {shndx: Int, contents: Bytes, relocations: List[reader.Reloc]}

## Sections that DIEs of type units refer to by offset.
export type TypeUnitSections = {abbrev: Bytes, str: Bytes, str_offsets: Bytes, str_offsets_relocations: List[reader.Reloc]}

## The relocated output debug sections read when address ranges are collected.
export type RangeSections = {info: Bytes, abbrev: Bytes, ranges: Bytes, addr: Bytes, rnglists: Bytes}

## A half-open address range.
export type Range = {start: Int, end: Int}

## A parsed DWARF unit header.
export type UnitHeader = {size: Int, header_size: Int, abbrev_offset: Int, type_die_offset: Int, signature: Int, version: Int, unit_type: Int, address_size: Int, offset_size: Int}

const WORD_SIZE = 8
const HASH_MASK = 72057594037927935

const UT_COMPILE = 1
const UT_TYPE = 2
const UT_PARTIAL = 3
const UT_SKELETON = 4
const UT_SPLIT_COMPILE = 5
const UT_SPLIT_TYPE = 6

const TAG_COMPILE_UNIT = 17
const TAG_NAMESPACE = 57
const TAG_SKELETON_UNIT = 74

const AT_NAME = 3
const AT_LOW_PC = 17
const AT_HIGH_PC = 18
const AT_LANGUAGE = 19
const AT_SPECIFICATION = 71
const AT_RANGES = 85
const AT_STR_OFFSETS_BASE = 114
const AT_ADDR_BASE = 115
const AT_RNGLISTS_BASE = 116

const LANG_C_PLUS_PLUS = 4
const LANG_C_PLUS_PLUS_11 = 26
const LANG_C_PLUS_PLUS_14 = 33

const FORM_ADDR = 1
const FORM_BLOCK2 = 3
const FORM_BLOCK4 = 4
const FORM_DATA2 = 5
const FORM_DATA4 = 6
const FORM_DATA8 = 7
const FORM_STRING = 8
const FORM_BLOCK = 9
const FORM_BLOCK1 = 10
const FORM_DATA1 = 11
const FORM_FLAG = 12
const FORM_SDATA = 13
const FORM_STRP = 14
const FORM_UDATA = 15
const FORM_REF_ADDR = 16
const FORM_REF1 = 17
const FORM_REF2 = 18
const FORM_REF4 = 19
const FORM_REF8 = 20
const FORM_REF_UDATA = 21
const FORM_SEC_OFFSET = 23
const FORM_EXPRLOC = 24
const FORM_FLAG_PRESENT = 25
const FORM_STRX = 26
const FORM_ADDRX = 27
const FORM_DATA16 = 30
const FORM_LINE_STRP = 31
const FORM_REF_SIG8 = 32
const FORM_IMPLICIT_CONST = 33
const FORM_LOCLISTX = 34
const FORM_RNGLISTX = 35
const FORM_STRX1 = 37
const FORM_STRX2 = 38
const FORM_STRX3 = 39
const FORM_STRX4 = 40
const FORM_ADDRX1 = 41
const FORM_ADDRX2 = 42
const FORM_ADDRX3 = 43
const FORM_ADDRX4 = 44

const RLE_END_OF_LIST = 0
const RLE_BASE_ADDRESSX = 1
const RLE_STARTX_ENDX = 2
const RLE_STARTX_LENGTH = 3
const RLE_OFFSET_PAIR = 4
const RLE_BASE_ADDRESS = 5
const RLE_START_END = 6
const RLE_START_LENGTH = 7

## The XXH3 hash kept to 56 bits, and the GNU kind, as the donor packs them.
export pure name_record(hash: Int, kind: Int, name: Bytes) -> NameRecord {
  NameRecord(hash: hash.word_and(HASH_MASK), kind: kind, name: name)
}

## Parses a DWARF 2 to 5 unit header at an offset. A DWARF64 unit has an 8-byte offset size.
export pure parse_unit_header(data: Bytes, pos: Int) -> Result[UnitHeader, failure.LinkError] {
  let first = reader.uint(data, pos, 4)?
  var at = first.next
  var unit_length = first.value
  var offset_size = 4
  var initial = 4
  if unit_length == 4294967295 {
    let big = reader.uint(data, at, 8)?
    unit_length = big.value
    at = big.next
    offset_size = 8
    initial = 12
  }
  let version_step = reader.uint(data, at, 2)?
  at = version_step.next
  let version = version_step.value
  if version > 5 { return Err(failure.LinkError.Usage(message: f"--gdb-index: DWARF version {version} is not supported")) }
  var hdr = UnitHeader(
    size: w.add(unit_length, initial), header_size: 0, abbrev_offset: 0, type_die_offset: 0, signature: 0,
    version: version, unit_type: UT_COMPILE, address_size: 0, offset_size: offset_size,
  )
  if version < 5 {
    let abbrev = reader.uint(data, at, offset_size)?
    at = abbrev.next
    hdr.abbrev_offset = abbrev.value
    let space = reader.uint(data, at, 1)?
    at = space.next
    hdr.address_size = space.value
  } else {
    let kind = reader.uint(data, at, 1)?
    at = kind.next
    hdr.unit_type = kind.value
    let space = reader.uint(data, at, 1)?
    at = space.next
    hdr.address_size = space.value
    let abbrev = reader.uint(data, at, offset_size)?
    at = abbrev.next
    hdr.abbrev_offset = abbrev.value
    if hdr.unit_type == UT_SKELETON or hdr.unit_type == UT_SPLIT_COMPILE {
      let dwo = reader.uint(data, at, 8)?
      at = dwo.next
    } else if hdr.unit_type == UT_TYPE or hdr.unit_type == UT_SPLIT_TYPE {
      let sig = reader.uint(data, at, 8)?
      at = sig.next
      hdr.signature = sig.value
      let die = reader.uint(data, at, offset_size)?
      at = die.next
      hdr.type_die_offset = die.value
    }
  }
  hdr.header_size = at - pos
  Ok(hdr)
}

## The position after a unit. A size beyond the end stops the scan; a non-positive size is damage.
export pure advance_unit(pos: Int, size: Int, limit: Int) -> Result[Int, failure.LinkError] {
  if size <= 0 { return Err(reader.truncated()) }
  if size > limit - pos { return Ok(limit) }
  Ok(pos + size)
}

## Whether a `.debug_info` contribution contains a DWARF 5 type unit.
export pure has_type_unit(data: Bytes) -> Result[Bool, failure.LinkError] {
  var pos = 0
  while pos < data.len() {
    let hdr = parse_unit_header(data, pos)?
    if hdr.unit_type == UT_TYPE { return Ok(true) }
    let next = advance_unit(pos, hdr.size, data.len())?
    if next == pos or next >= data.len() { return Ok(false) }
    pos = next
  }
  Ok(false)
}

pure read_scalar(data: Bytes, pos: Int, form: Int, offset_size: Int) -> Result[reader.Step, failure.LinkError] {
  if form == FORM_FLAG_PRESENT { return Ok(reader.Step(value: 0, next: pos)) }
  if form == FORM_DATA1 or form == FORM_FLAG or form == FORM_STRX1 or form == FORM_ADDRX1 or form == FORM_REF1 {
    return reader.uint(data, pos, 1)
  }
  if form == FORM_DATA2 or form == FORM_STRX2 or form == FORM_ADDRX2 or form == FORM_REF2 {
    return reader.uint(data, pos, 2)
  }
  if form == FORM_STRX3 or form == FORM_ADDRX3 { return reader.uint(data, pos, 3) }
  if form == FORM_DATA4 or form == FORM_STRX4 or form == FORM_ADDRX4 or form == FORM_REF4 {
    return reader.uint(data, pos, 4)
  }
  if form == FORM_DATA8 or form == FORM_REF8 or form == FORM_REF_SIG8 { return reader.uint(data, pos, 8) }
  if form == FORM_STRP or form == FORM_SEC_OFFSET or form == FORM_LINE_STRP { return reader.uint(data, pos, offset_size) }
  if form == FORM_ADDR or form == FORM_REF_ADDR { return reader.uint(data, pos, WORD_SIZE) }
  if form == FORM_STRX or form == FORM_ADDRX or form == FORM_UDATA or form == FORM_REF_UDATA or form == FORM_LOCLISTX or form == FORM_RNGLISTX {
    return reader.uleb(data, pos)
  }
  if form == FORM_SDATA { return reader.sleb(data, pos) }
  if form == FORM_STRING {
    let text = reader.cstr(data, pos)?
    return Ok(reader.Step(value: 0, next: text.next))
  }
  if form == FORM_DATA16 {
    match reader.take(data, pos, 16) {
      Ok(_) => return Ok(reader.Step(value: 0, next: pos + 16)),
      Err(problem) => return Err(problem),
    }
  }
  if form == FORM_BLOCK1 or form == FORM_BLOCK2 or form == FORM_BLOCK4 or form == FORM_BLOCK or form == FORM_EXPRLOC {
    var length = 0
    var at = pos
    if form == FORM_BLOCK1 {
      let size = reader.uint(data, at, 1)?
      length = size.value
      at = size.next
    } else if form == FORM_BLOCK2 {
      let size = reader.uint(data, at, 2)?
      length = size.value
      at = size.next
    } else if form == FORM_BLOCK4 {
      let size = reader.uint(data, at, 4)?
      length = size.value
      at = size.next
    } else {
      let size = reader.uleb(data, at)?
      length = size.value
      at = size.next
    }
    match reader.take(data, at, length) {
      Ok(_) => return Ok(reader.Step(value: 0, next: at + length)),
      Err(problem) => return Err(problem),
    }
  }
  Err(failure.LinkError.Usage(message: f"--gdb-index: unhandled debug info form: {w.hex(form)}"))
}

type Abbrev = {tag: Int, has_children: Bool, pos: Int}

pure find_abbrev(section: Bytes, offset: Int, code: Int) -> Result[Abbrev, failure.LinkError] {
  var pos = offset
  loop {
    let record = reader.uleb(section, pos)?
    pos = record.next
    if record.value == 0 {
      return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_abbrev does not contain a record for a .debug_info record"))
    }
    let tag = reader.uleb(section, pos)?
    pos = tag.next
    let children = reader.uint(section, pos, 1)?
    pos = children.next
    if record.value == code {
      return Ok(Abbrev(tag: tag.value, has_children: children.value != 0, pos: pos))
    }
    loop {
      let name = reader.uleb(section, pos)?
      pos = name.next
      let form = reader.uleb(section, pos)?
      pos = form.next
      if name.value == 0 and form.value == 0 { break }
      if form.value == FORM_IMPLICIT_CONST {
        let skip = reader.uleb(section, pos)?
        pos = skip.next
      }
    }
  }
  Err(reader.truncated())
}

type Die = {tag: Int, name: Bytes?, specification: Int?, language: Int}
type DieFound = {die: Die, parents: List[Die]}
type NameAttr = {form: Int, pos: Int, value: Int}

pure find_die(secs: TypeUnitSections, input: DebugInfoInput, start: Int, hdr: UnitHeader, offset: Int) -> Result[DieFound?, failure.LinkError] {
  let size = hdr.offset_size
  let abbrev_field = start + (if size == 8 { 16 } else { 8 })
  let abbrev_offset = reader.relocated(input.relocations, abbrev_field, abbrev_field + size, hdr.abbrev_offset)
  var str_offsets_base = 0
  var pos = start + hdr.header_size
  var parents: List[Die] = []
  loop {
    let die_offset = pos - start
    let code = reader.uleb(input.contents, pos)?
    pos = code.next
    if code.value == 0 {
      if parents.is_empty() { return Ok(null) }
      parents = parents[0..parents.len() - 1]
      if parents.is_empty() { return Ok(null) }
      continue
    }
    let abbrev = find_abbrev(secs.abbrev, abbrev_offset, code.value)?
    var die = Die(tag: abbrev.tag, name: null, specification: null, language: 0)
    var name_attr: NameAttr? = null
    var apos = abbrev.pos
    loop {
      let name = reader.uleb(secs.abbrev, apos)?
      apos = name.next
      let form = reader.uleb(secs.abbrev, apos)?
      apos = form.next
      if name.value == 0 and form.value == 0 { break }
      let before = pos
      var val = 0
      if form.value == FORM_IMPLICIT_CONST {
        let constant = reader.sleb(secs.abbrev, apos)?
        apos = constant.next
        val = constant.value
      } else {
        let scalar = read_scalar(input.contents, pos, form.value, hdr.offset_size)?
        pos = scalar.next
        val = reader.relocated(input.relocations, before, pos, scalar.value)
      }
      if name.value == AT_NAME {
        name_attr = NameAttr(form: form.value, pos: before, value: val)
      } else if name.value == AT_SPECIFICATION {
        die.specification = val
      } else if name.value == AT_LANGUAGE {
        die.language = val
      } else if name.value == AT_STR_OFFSETS_BASE {
        str_offsets_base = val
      }
    }
    if name_attr != null {
      let attr = name_attr ?? NameAttr(form: 0, pos: 0, value: 0)
      if attr.form == FORM_STRING {
        let text = reader.cstr(input.contents, attr.pos)?
        die.name = text.data
      } else if attr.form == FORM_STRP {
        let text = reader.cstr(secs.str, attr.value)?
        die.name = text.data
      } else if attr.form == FORM_STRX or (attr.form >= FORM_STRX1 and attr.form <= FORM_STRX4) {
        let entry = w.add(str_offsets_base, w.mul(attr.value, size))
        let raw = reader.uint(secs.str_offsets, entry, size)?
        let str_offset = reader.relocated(secs.str_offsets_relocations, entry, w.add(entry, size), raw.value)
        let text = reader.cstr(secs.str, str_offset)?
        die.name = text.data
      }
    }
    if die_offset == offset { return Ok(DieFound(die: die, parents: parents)) }
    if abbrev.has_children { parents += [die] }
  }
  Ok(null)
}

## The index name of the type a DWARF 5 type unit defines, qualified by its enclosing scopes.
export pure read_type_name(secs: TypeUnitSections, input: DebugInfoInput, start: Int, hdr: UnitHeader) -> Result[NameRecord?, failure.LinkError] {
  if hdr.unit_type != UT_TYPE { return Ok(null) }
  let found = find_die(secs, input, start, hdr, hdr.type_die_offset)?
  if found == null { return Ok(null) }
  let first = found ?? DieFound(die: Die(tag: 0, name: null, specification: null, language: 0), parents: [])
  var die = first.die
  var parents = first.parents
  if die.specification != null {
    let spec = die.specification ?? 0
    let second = find_die(secs, input, start, hdr, spec)?
    if second == null { return Ok(null) }
    let located = second ?? DieFound(die: die, parents: [])
    parents = located.parents
  }
  if parents.is_empty() { return Ok(null) }
  let root = parents[0]
  var parts: List[Bytes] = []
  for index in range(1, parents.len()) {
    let parent = parents[index]
    if parent.name != null {
      parts += [parent.name ?? b""]
    } else if parent.tag == TAG_NAMESPACE {
      parts += [b"(anonymous namespace)"]
    } else {
      return Ok(null)
    }
    parts += [b"::"]
  }
  if die.name == null { return Ok(null) }
  parts += [die.name ?? b""]
  let name = bytes.concat(parts)
  let is_cxx = root.language == LANG_C_PLUS_PLUS or root.language == LANG_C_PLUS_PLUS_11 or root.language == LANG_C_PLUS_PLUS_14
  let kind = if is_cxx { 16 } else { 144 }
  Ok(name_record(xxh3.of(name), kind, name))
}

type Attr = {form: Int, value: Int}

pure addr_at(addr: Bytes, addr_base: Int?, index: Int) -> Result[Int, failure.LinkError] {
  if addr_base == null { return Err(reader.truncated()) }
  let base = addr_base ?? 0
  let at = w.add(base, w.mul(index, WORD_SIZE))
  let value = reader.uint(addr, at, WORD_SIZE)?
  Ok(value.value)
}

pure read_debug_ranges(data: Bytes, offset: Int, base: Int) -> Result[List[Range], failure.LinkError] {
  var pos = offset
  var current = base
  var ranges: List[Range] = []
  loop {
    let start = reader.uint(data, pos, WORD_SIZE)?
    pos = start.next
    let end = reader.uint(data, pos, WORD_SIZE)?
    pos = end.next
    if start.value == 0 and end.value == 0 { return Ok(ranges) }
    if start.value == -1 {
      current = end.value
    } else {
      ranges += [Range(start: w.add(start.value, current), end: w.add(end.value, current))]
    }
  }
  Ok(ranges)
}

pure read_rnglist(data: Bytes, offset: Int, addr: Bytes, addr_base: Int?, base: Int) -> Result[List[Range], failure.LinkError] {
  var pos = offset
  var current = base
  var ranges: List[Range] = []
  loop {
    let kind = reader.uint(data, pos, 1)?
    pos = kind.next
    if kind.value == RLE_END_OF_LIST { return Ok(ranges) }
    if kind.value == RLE_BASE_ADDRESSX {
      let index = reader.uleb(data, pos)?
      pos = index.next
      current = addr_at(addr, addr_base, index.value)?
    } else if kind.value == RLE_STARTX_ENDX {
      let first = reader.uleb(data, pos)?
      pos = first.next
      let second = reader.uleb(data, pos)?
      pos = second.next
      ranges += [Range(start: addr_at(addr, addr_base, first.value)?, end: addr_at(addr, addr_base, second.value)?)]
    } else if kind.value == RLE_STARTX_LENGTH {
      let first = reader.uleb(data, pos)?
      pos = first.next
      let length = reader.uleb(data, pos)?
      pos = length.next
      let start = addr_at(addr, addr_base, first.value)?
      ranges += [Range(start: start, end: w.add(start, length.value))]
    } else if kind.value == RLE_OFFSET_PAIR {
      let first = reader.uleb(data, pos)?
      pos = first.next
      let second = reader.uleb(data, pos)?
      pos = second.next
      if current != 0 {
        ranges += [Range(start: w.add(current, first.value), end: w.add(current, second.value))]
      }
    } else if kind.value == RLE_BASE_ADDRESS {
      let address = reader.uint(data, pos, WORD_SIZE)?
      pos = address.next
      current = address.value
    } else if kind.value == RLE_START_END {
      let first = reader.uint(data, pos, WORD_SIZE)?
      pos = first.next
      let second = reader.uint(data, pos, WORD_SIZE)?
      pos = second.next
      ranges += [Range(start: first.value, end: second.value)]
    } else if kind.value == RLE_START_LENGTH {
      let first = reader.uint(data, pos, WORD_SIZE)?
      pos = first.next
      let length = reader.uleb(data, pos)?
      pos = length.next
      ranges += [Range(start: first.value, end: w.add(first.value, length.value))]
    } else {
      return Err(failure.LinkError.Usage(message: f"--gdb-index: unknown .debug_rnglists entry kind: {w.hex(kind.value)}"))
    }
  }
  Ok(ranges)
}

## The address ranges a compilation unit at `offset` in the output `.debug_info` describes.
export pure address_ranges(secs: RangeSections, offset: Int) -> Result[List[Range], failure.LinkError] {
  let hdr = parse_unit_header(secs.info, offset)?
  if hdr.address_size != WORD_SIZE {
    return Err(failure.LinkError.Usage(message: f"--gdb-index: unsupported address size {hdr.address_size}"))
  }
  let code = reader.uleb(secs.info, offset + hdr.header_size)?
  let abbrev = find_abbrev(secs.abbrev, hdr.abbrev_offset, code.value)?
  if abbrev.tag != TAG_COMPILE_UNIT and abbrev.tag != TAG_SKELETON_UNIT {
    return Err(failure.LinkError.Usage(message: f"--gdb-index: the first entry's tag is not DW_TAG_compile_unit/DW_TAG_skeleton_unit but {w.hex(abbrev.tag)}"))
  }
  var low_pc: Attr? = null
  var high_pc: Attr? = null
  var ranges_attr: Attr? = null
  var rnglists_base: Int? = null
  var addr_base: Int? = null
  var pos = code.next
  var apos = abbrev.pos
  loop {
    let name = reader.uleb(secs.abbrev, apos)?
    apos = name.next
    let form = reader.uleb(secs.abbrev, apos)?
    apos = form.next
    if name.value == 0 and form.value == 0 { break }
    let scalar = read_scalar(secs.info, pos, form.value, hdr.offset_size)?
    pos = scalar.next
    let val = scalar.value
    if name.value == AT_LOW_PC {
      low_pc = Attr(form: form.value, value: val)
    } else if name.value == AT_HIGH_PC {
      high_pc = Attr(form: form.value, value: val)
    } else if name.value == AT_RNGLISTS_BASE {
      rnglists_base = val
    } else if name.value == AT_ADDR_BASE {
      addr_base = val
    } else if name.value == AT_RANGES {
      ranges_attr = Attr(form: form.value, value: val)
    }
  }
  var base = 0
  if low_pc != null { base = (low_pc ?? Attr(form: 0, value: 0)).value }
  if ranges_attr != null {
    let attr = ranges_attr ?? Attr(form: 0, value: 0)
    if hdr.version <= 4 {
      return read_debug_ranges(secs.ranges, attr.value, base)
    }
    if attr.form == FORM_SEC_OFFSET {
      return read_rnglist(secs.rnglists, attr.value, secs.addr, addr_base, base)
    }
    if rnglists_base == null {
      return Err(failure.LinkError.Usage(message: "--gdb-index: missing DW_AT_rnglists_base"))
    }
    let list_base = rnglists_base ?? 0
    let entry_at = w.add(list_base, w.mul(attr.value, hdr.offset_size))
    let entry = reader.uint(secs.rnglists, entry_at, hdr.offset_size)?
    let list_at = w.add(list_base, entry.value)
    return read_rnglist(secs.rnglists, list_at, secs.addr, addr_base, base)
  }
  if low_pc != null and high_pc != null {
    let lo_attr = low_pc ?? Attr(form: 0, value: 0)
    let hi_attr = high_pc ?? Attr(form: 0, value: 0)
    var lo = 0
    if lo_attr.form == FORM_ADDR {
      lo = lo_attr.value
    } else if lo_attr.form == FORM_ADDRX or lo_attr.form == FORM_ADDRX1 or lo_attr.form == FORM_ADDRX2 or lo_attr.form == FORM_ADDRX4 {
      lo = addr_at(secs.addr, addr_base, lo_attr.value)?
    } else {
      return Err(failure.LinkError.Usage(message: f"--gdb-index: unhandled form for DW_AT_low_pc: {w.hex(lo_attr.form)}"))
    }
    var hi = 0
    if hi_attr.form == FORM_ADDR {
      hi = hi_attr.value
    } else if hi_attr.form == FORM_ADDRX or hi_attr.form == FORM_ADDRX1 or hi_attr.form == FORM_ADDRX2 or hi_attr.form == FORM_ADDRX4 {
      hi = addr_at(secs.addr, addr_base, hi_attr.value)?
    } else if hi_attr.form == FORM_UDATA or hi_attr.form == FORM_DATA1 or hi_attr.form == FORM_DATA2 or hi_attr.form == FORM_DATA4 or hi_attr.form == FORM_DATA8 {
      hi = w.add(lo, hi_attr.value)
    } else {
      return Err(failure.LinkError.Usage(message: f"--gdb-index: unhandled form for DW_AT_high_pc: {w.hex(hi_attr.form)}"))
    }
    return Ok([Range(start: lo, end: hi)])
  }
  Ok([])
}
