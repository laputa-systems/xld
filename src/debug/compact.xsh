##! Rewrites DWARF compilation units for --compact-debug: drops dead subprograms, re-encodes
##! attribute forms that can shrink, and updates unit offsets.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.debug.index as debug_index
use src.reloc.apply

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

const AT_SIBLING = 1
const AT_LOCATION = 2
const AT_LOW_PC = 17
const AT_HIGH_PC = 18
const AT_CONST_VALUE = 28
const AT_NAME = 3
const AT_RANGES = 85
const AT_ENTRY_PC = 82
const AT_STMT_LIST = 16

const TAG_COMPILE_UNIT = 17
const TAG_NAMESPACE = 57
const TAG_SUBPROGRAM = 46
const TAG_VARIABLE = 52
const TAG_LEXICAL_BLOCK = 11
const TAG_INLINED_SUBROUTINE = 29

const UT_COMPILE = 1
const OMIT = 0

const INFO_SECTION = ".debug_info"
const ABBREV_SECTION = ".debug_abbrev"
const ARANGES_SECTION = ".debug_aranges"
const PUBNAMES_SECTION = ".debug_gnu_pubnames"
const PUBTYPES_SECTION = ".debug_gnu_pubtypes"

type Span = {value: Int, next: Int}
type AttrDecl = {name: Int, form: Int, out: Int, implicit: List[Int]}
type Decl = {tag: Int, children: Bool, attrs: List[AttrDecl]}
type Table = {decls: List[Decl], found: Bool}

type FormValue = {next: Int, value: Int, block_start: Int, block_len: Int}

type DieRec = {start: Int, end: Int, parent: Int, depth: Int, tag: Int, low_zero: Bool, has_high_pc: Bool, keep: Bool, refs: List[Int]}

type UnitInfo = {start: Int, size: Int, fmt: Int, version: Int, addr_size: Int, header_size: Int, abbrev_offset: Int, abbrev_pos: Int, len_size: Int}

type ScanResult = {records: List[DieRec], dead: List[Range], extra: Int, table: Table}

type Range = {start: Int, end: Int}

type Patch = {offset: Int, size: Int, target: Int, leb: Bool}

type Rewritten = {bytes: Bytes, size: Int}

type PieceBytes = {object: Int, section: Int, offset: Int, data: Bytes, units: List[UnitInfo], units_ok: Bool, movable: Bool}

type ChunkData = {data: Bytes, pieces: List[PieceBytes]}

type ScannedPiece = {piece: PieceBytes, scans: List[ScanResult]}

type Compaction = {layout: plan.Layout, moved: List[debug_index.Moved], changed: Bool}

pure smaller(a: Int, b: Int) -> Int {
  if a < b { a } else { b }
}

pure aligned(value: Int, align: Int) -> Int {
  let step = if align <= 1 { 1 } else { align }
  (value + step - 1) / step * step
}

pure ints_of(data: Bytes, start: Int, stop: Int) -> List[Int] {
  [data.byte_at(index) ?? 0 for index in range(start, stop)]
}

pure read_le(data: Bytes, at: Int, width: Int) -> Int {
  var value = 0
  for index in range(width) {
    let octet = data.byte_at(at + index) ?? 0
    if index < 8 { value = value.word_or(octet.word_shl(index * 8)) }
  }
  value
}

pure has_bytes(data: Bytes, at: Int, width: Int) -> Bool {
  at >= 0 and width >= 0 and at <= data.len() and width <= data.len() - at
}

pure read_step(data: Bytes, at: Int, width: Int) -> Span? {
  if !has_bytes(data, at, width) { return null }
  Span(value: read_le(data, at, width), next: at + width)
}

pure read_uleb(data: Bytes, at: Int) -> Span? {
  var value = 0
  var pos = at
  var shift = 0
  var count = 0
  loop {
    let octet = data.byte_at(pos)
    if octet == null { return null }
    let byte = octet ?? 0
    pos += 1
    count += 1
    if shift < 64 { value = value.word_or(byte.word_and(127).word_shl(shift)) }
    if byte.word_and(128) == 0 { return Span(value: value, next: pos) }
    if count >= 10 { return null }
    shift += 7
  }
  null
}

pure uleb_bytes(value: Int) -> List[Int] {
  var parts: List[Int] = []
  var rest = value
  loop {
    let chunk = rest.word_and(127)
    rest = rest.word_shr(7)
    if rest == 0 {
      parts += [chunk]
      return parts
    }
    parts += [chunk.word_or(128)]
  }
  parts
}

pure uleb_size(value: Int) -> Int {
  var rest = value
  var count = 1
  while rest >= 128 {
    rest = rest.word_shr(7)
    count += 1
  }
  count
}

pure skip_sleb(data: Bytes, at: Int) -> Int? {
  var pos = at
  var count = 0
  loop {
    let octet = data.byte_at(pos)
    if octet == null { return null }
    pos += 1
    count += 1
    if (octet ?? 0).word_and(128) == 0 { return pos }
    if count >= 10 { return null }
  }
  null
}

pure width_of(form: Int, addr_size: Int, offset_size: Int) -> Int {
  if form == FORM_FLAG_PRESENT or form == FORM_IMPLICIT_CONST { return 0 }
  if form == FORM_DATA1 or form == FORM_FLAG or form == FORM_REF1 or form == FORM_STRX1 or form == FORM_ADDRX1 { return 1 }
  if form == FORM_DATA2 or form == FORM_REF2 or form == FORM_STRX2 or form == FORM_ADDRX2 { return 2 }
  if form == FORM_STRX3 or form == FORM_ADDRX3 { return 3 }
  if form == FORM_DATA4 or form == FORM_REF4 or form == FORM_STRX4 or form == FORM_ADDRX4 { return 4 }
  if form == FORM_DATA8 or form == FORM_REF8 or form == FORM_REF_SIG8 { return 8 }
  if form == FORM_ADDR { return addr_size }
  if form == FORM_STRP or form == FORM_LINE_STRP or form == FORM_SEC_OFFSET { return offset_size }
  if form == FORM_DATA16 { return 16 }
  -1
}

pure initial_out(name: Int, form: Int, tag: Int, unit_len: Int) -> Int {
  if name == AT_SIBLING {
    if form < FORM_REF_ADDR or form > FORM_REF_UDATA { return -1 }
    if tag != TAG_NAMESPACE { return OMIT }
    return form
  }
  if form == FORM_REF4 and unit_len < 53687091 { return FORM_REF_UDATA }
  if form == FORM_REF1 or form == FORM_REF2 or form == FORM_REF8 { return FORM_REF_UDATA }
  if name == AT_HIGH_PC and (form == FORM_DATA4 or form == FORM_DATA8) { return FORM_UDATA }
  form
}

pure read_form(data: Bytes, at: Int, form: Int, addr_size: Int, offset_size: Int, name: Int) -> FormValue? {
  let empty = FormValue(next: at, value: 0, block_start: at, block_len: 0)
  if form == FORM_REF_ADDR { return null }
  if form == FORM_FLAG_PRESENT or form == FORM_IMPLICIT_CONST { return empty }
  if form == FORM_STRING {
    let end = data.find(b"\0", start: at)
    if end == null { return null }
    let stop = end ?? at
    return FormValue(next: stop + 1, value: 0, block_start: at, block_len: 0)
  }
  if form == FORM_UDATA or form == FORM_STRX or form == FORM_ADDRX or form == FORM_REF_UDATA
    or form == FORM_LOCLISTX or form == FORM_RNGLISTX {
    let step = read_uleb(data, at)
    if step == null { return null }
    let got = step ?? Span(value: 0, next: at)
    return FormValue(next: got.next, value: got.value, block_start: at, block_len: 0)
  }
  if form == FORM_SDATA {
    let stop = skip_sleb(data, at)
    if stop == null { return null }
    return FormValue(next: stop ?? at, value: 0, block_start: at, block_len: 0)
  }
  if form == FORM_BLOCK1 or form == FORM_BLOCK2 or form == FORM_BLOCK4 or form == FORM_BLOCK or form == FORM_EXPRLOC {
    var pos = at
    var length = 0
    if form == FORM_BLOCK1 {
      let step = read_step(data, pos, 1)
      if step == null { return null }
      let got = step ?? Span(value: 0, next: pos)
      length = got.value
      pos = got.next
    } else if form == FORM_BLOCK2 {
      let step = read_step(data, pos, 2)
      if step == null { return null }
      let got = step ?? Span(value: 0, next: pos)
      length = got.value
      pos = got.next
    } else if form == FORM_BLOCK4 {
      let step = read_step(data, pos, 4)
      if step == null { return null }
      let got = step ?? Span(value: 0, next: pos)
      length = got.value
      pos = got.next
    } else {
      let step = read_uleb(data, pos)
      if step == null { return null }
      let got = step ?? Span(value: 0, next: pos)
      length = got.value
      pos = got.next
    }
    if !has_bytes(data, pos, length) { return null }
    return FormValue(next: pos + length, value: 0, block_start: pos, block_len: length)
  }
  let width = width_of(form, addr_size, offset_size)
  if width < 0 { return null }
  let step = read_step(data, at, width)
  if step == null { return null }
  let got = step ?? Span(value: 0, next: at)
  FormValue(next: got.next, value: got.value, block_start: at, block_len: 0)
}

pure is_location_attr(name: Int) -> Bool {
  name == 2 or name == 25 or name == 42 or name == 56 or name == 64 or name == 70 or name == 72 or name == 74 or name == 77
}

pure is_expr_attr(name: Int, form: Int) -> Bool {
  if form == FORM_EXPRLOC { return true }
  if form == FORM_BLOCK or form == FORM_BLOCK1 or form == FORM_BLOCK2 or form == FORM_BLOCK4 {
    if is_location_attr(name) { return true }
    if name >= 11 and name <= 13 { return true }
    if name == 34 or name == 46 or name == 47 or name == 55 { return true }
    if name >= 78 and name <= 81 { return true }
    if name == 113 or name == 126 { return true }
    if name >= 131 and name <= 134 { return true }
    if name >= 8465 and name <= 8468 { return true }
  }
  false
}

pure skip_expr_leb(data: Bytes, at: Int) -> Int? {
  skip_sleb(data, at)
}

# Walks an expression for DIE references and storage hints.
pure scan_expr(data: Bytes, start: Int, length: Int, addr_size: Int, offset_size: Int) -> Result[Span, failure.LinkError] {
  var p = start
  let stop = start + length
  var depth = 0
  var storage = 0
  let begin = p
  if length == 0 { return Ok(Span(value: 0, next: start)) }
  loop {
    if p >= stop { break }
    let first = p == begin
    let op = data.byte_at(p) ?? 0
    p += 1
    if op == 6 or (op >= 18 and op <= 20) or (op >= 22 and op <= 34) or (op >= 36 and op <= 39) or (op >= 41 and op <= 46) or (op >= 48 and op <= 111) or op == 150 or op == 151 or op == 156 or op == 159 or op == 240 {
      ()
    } else if op == 155 or op == 224 {
      storage = 1
    } else if op == 3 {
      storage = 1
      if !has_bytes(data, p, addr_size) { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p += addr_size
    } else if op == 161 or op == 162 or op == 251 or op == 252 {
      storage = 1
      let step = read_uleb(data, p)
      if step == null { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p = (step ?? Span(value: 0, next: p)).next
    } else if op == 152 or op == 153 or op == 154 or op == 160 or op == 242 or op == 250 {
      return Err(failure.LinkError.Usage(message: "--compact-debug: expression DIE reference"))
    } else if (op >= 164 and op <= 169) or (op >= 244 and op <= 247) or op == 249 {
      return Err(failure.LinkError.Usage(message: "--compact-debug: expression DIE reference"))
    } else if op == 8 or op == 9 or op == 21 or op == 148 or op == 149 {
      if p + 1 > stop { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p += 1
    } else if op == 10 or op == 11 or op == 40 or op == 47 {
      if p + 2 > stop { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p += 2
    } else if op == 12 or op == 13 {
      if p + 4 > stop { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p += 4
    } else if op == 14 or op == 15 {
      if p + 8 > stop { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p += 8
    } else if op == 16 or op == 17 or op == 35 or (op >= 112 and op <= 145) or op == 147 {
      let step = skip_expr_leb(data, p)
      if step == null { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p = step ?? p
    } else if op == 146 or op == 157 {
      var step = skip_expr_leb(data, p)
      if step == null { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p = step ?? p
      step = skip_expr_leb(data, p)
      if step == null { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      p = step ?? p
    } else if op == 158 or op == 163 or op == 243 {
      let sizestep = read_uleb(data, p)
      if sizestep == null { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      let got = sizestep ?? Span(value: 0, next: p)
      if !has_bytes(data, got.next, got.value) { return Err(failure.LinkError.Usage(message: "--compact-debug: bad expression")) }
      if op != 158 {
        depth += 1
        if depth > 32 { return Err(failure.LinkError.Usage(message: "--compact-debug: expression nesting")) }
        return Err(failure.LinkError.Usage(message: "--compact-debug: nested expression"))
      }
      p = got.next + got.value
    } else {
      return Err(failure.LinkError.Usage(message: "--compact-debug: unknown expression opcode"))
    }
    if first and p >= stop and ((op >= 8 and op <= 17) or (op >= 48 and op <= 79)) { storage = 1 }
  }
  if p != stop { return Err(failure.LinkError.Usage(message: "--compact-debug: expression length")) }
  Ok(Span(value: storage, next: p))
}

pure parse_abbrev(section: Bytes, at: Int, unit_len: Int) -> Table {
  var decls: List[Decl] = [Decl(tag: 0, children: false, attrs: [])]
  var pos = at
  loop {
    let code_step = read_uleb(section, pos)
    if code_step == null { return Table(decls: [], found: false) }
    let code = code_step ?? Span(value: 0, next: pos)
    pos = code.next
    if code.value == 0 { return Table(decls: decls, found: true) }
    if code.value != decls.len() { return Table(decls: [], found: false) }
    let tag_step = read_uleb(section, pos)
    if tag_step == null { return Table(decls: [], found: false) }
    let tag = tag_step ?? Span(value: 0, next: pos)
    pos = tag.next
    let child_byte = section.byte_at(pos)
    if child_byte == null { return Table(decls: [], found: false) }
    pos += 1
    var attrs: List[AttrDecl] = []
    loop {
      let name_step = read_uleb(section, pos)
      if name_step == null { return Table(decls: [], found: false) }
      let name = name_step ?? Span(value: 0, next: pos)
      pos = name.next
      let form_step = read_uleb(section, pos)
      if form_step == null { return Table(decls: [], found: false) }
      let form = form_step ?? Span(value: 0, next: pos)
      pos = form.next
      if name.value == 0 and form.value == 0 { break }
      var implicit: List[Int] = []
      if form.value == FORM_IMPLICIT_CONST {
        let start = pos
        let stop = skip_sleb(section, pos)
        if stop == null { return Table(decls: [], found: false) }
        pos = stop ?? pos
        implicit = ints_of(section, start, pos)
      }
      let out = initial_out(name.value, form.value, tag.value, unit_len)
      if out < 0 { return Table(decls: [], found: false) }
      attrs += [AttrDecl(name: name.value, form: form.value, out: out, implicit: implicit)]
    }
    decls += [Decl(tag: tag.value, children: (child_byte ?? 0) != 0, attrs: attrs)]
  }
  Table(decls: [], found: false)
}

pure unit_header(data: Bytes, at: Int) -> UnitInfo? {
  let first = read_step(data, at, 4)
  if first == null { return null }
  let initial = first ?? Span(value: 0, next: at)
  var fmt = 4
  var len_size = 4
  var length = initial.value
  var pos = initial.next
  if length == 4294967295 {
    let big = read_step(data, pos, 8)
    if big == null { return null }
    let wide = big ?? Span(value: 0, next: pos)
    fmt = 8
    len_size = 12
    length = wide.value
    pos = wide.next
  }
  if length <= 0 or length > 4294967295 { return null }
  let size = len_size + length
  if size <= 0 or !has_bytes(data, at, size) { return null }
  let version_step = read_step(data, pos, 2)
  if version_step == null { return null }
  let version = (version_step ?? Span(value: 0, next: pos)).value
  pos += 2
  var addr_size = 0
  var header_size = 0
  var abbrev_pos = 0
  if version == 4 {
    abbrev_pos = pos - at
    let abbrev = read_step(data, pos, fmt)
    if abbrev == null { return null }
    pos = (abbrev ?? Span(value: 0, next: pos)).next
    let addr = read_step(data, pos, 1)
    if addr == null { return null }
    addr_size = (addr ?? Span(value: 0, next: pos)).value
    pos += 1
    header_size = pos - at
  } else if version == 5 {
    let kind = read_step(data, pos, 1)
    if kind == null { return null }
    let unit_type = (kind ?? Span(value: 0, next: pos)).value
    pos += 1
    if unit_type != UT_COMPILE { return null }
    let addr = read_step(data, pos, 1)
    if addr == null { return null }
    addr_size = (addr ?? Span(value: 0, next: pos)).value
    pos += 1
    abbrev_pos = pos - at
    let abbrev = read_step(data, pos, fmt)
    if abbrev == null { return null }
    pos = (abbrev ?? Span(value: 0, next: pos)).next
    header_size = pos - at
  } else {
    return null
  }
  if addr_size != 4 and addr_size != 8 { return null }
  if size <= header_size { return null }
  let abbrev_value = read_le(data, at + abbrev_pos, fmt)
  UnitInfo(start: at, size: size, fmt: fmt, version: version, addr_size: addr_size, header_size: header_size, abbrev_offset: abbrev_value, abbrev_pos: abbrev_pos, len_size: len_size)
}

pure all_units(data: Bytes) -> List[UnitInfo]? {
  var units: List[UnitInfo] = []
  var pos = 0
  while pos < data.len() {
    if !has_bytes(data, pos, 4) { return null }
    let first = read_le(data, pos, 4)
    var size = 0
    if first == 4294967295 {
      if !has_bytes(data, pos, 12) { return null }
      size = 12 + read_le(data, pos + 4, 8)
    } else {
      size = 4 + first
    }
    if size <= 4 or size > data.len() - pos { return null }
    let info = unit_header(data, pos)
    if info != null {
      units += [info ?? UnitInfo(start: pos, size: size, fmt: 4, version: 0, addr_size: 0, header_size: 0, abbrev_offset: 0, abbrev_pos: 0, len_size: 4)]
    } else {
      let version = read_le(data, pos + (if first == 4294967295 { 12 } else { 4 }), 2)
      let fmt = if first == 4294967295 { 8 } else { 4 }
      let len_size = if first == 4294967295 { 12 } else { 4 }
      units += [UnitInfo(start: pos, size: size, fmt: fmt, version: version, addr_size: 0, header_size: 0, abbrev_offset: 0, abbrev_pos: 0, len_size: len_size)]
    }
    pos += size
  }
  units
}

pure supports_compaction(units: List[UnitInfo], piece_len: Int) -> Bool {
  if units.is_empty() { return false }
  for info in units {
    if info.header_size == 0 { return false }
    if info.start < 0 or info.start + info.size > piece_len { return false }
  }
  true
}

pure scan_unit(data: Bytes, info: UnitInfo, abbrev: Bytes) -> ScanResult? {
  let unit = data.slice(info.start, length: info.size)
  let table = parse_abbrev(abbrev, info.abbrev_offset, unit.len())
  if !table.found { return null }
  var records: List[DieRec] = []
  var stack: List[Int] = []
  var pos = info.header_size
  var extra = 0
  var root = -1
  while pos < unit.len() {
    let start = pos
    let code_step = read_uleb(unit, pos)
    if code_step == null { return null }
    let code = code_step ?? Span(value: 0, next: pos)
    pos = code.next
    if code.value == 0 {
      if stack.is_empty() { return null }
      let index = stack[stack.len() - 1]
      stack = stack[0..stack.len() - 1]
      records[index].end = pos
      if stack.is_empty() and pos < unit.len() { return null }
      continue
    }
    if stack.is_empty() and root >= 0 { return null }
    if code.value >= table.decls.len() { return null }
    let decl = table.decls[code.value]
    if stack.is_empty() {
      if decl.tag != TAG_COMPILE_UNIT { return null }
      if root >= 0 { return null }
    } else if decl.tag == TAG_COMPILE_UNIT {
      return null
    }
    var low_zero = false
    var has_high = false
    var keep = false
    var refs: List[Int] = []
    for attr in decl.attrs {
      let attr_at = pos
      let fv = read_form(unit, pos, attr.form, info.addr_size, info.fmt, attr.name)
      if fv == null { return null }
      let value = fv ?? FormValue(next: pos, value: 0, block_start: pos, block_len: 0)
      pos = value.next
      if attr.form == FORM_REF1 or attr.form == FORM_REF2 or attr.form == FORM_REF4 or attr.form == FORM_REF8 or attr.form == FORM_REF_UDATA {
        if attr.form == FORM_REF1 or attr.form == FORM_REF2 or attr.form == FORM_REF_UDATA { extra += 1 }
        if value.value < 0 or value.value > unit.len() { return null }
        if attr.out != OMIT { refs += [value.value] }
      }
      if attr.out == OMIT { continue }
      if attr.name == AT_LOW_PC and stack.len() > 0 {
        if attr.form == FORM_ADDR and value.value == 0 { low_zero = true }
      } else if attr.name == AT_HIGH_PC {
        has_high = true
        if attr.out == FORM_UDATA and attr.form != FORM_UDATA {
          let original = width_of(attr.form, info.addr_size, info.fmt)
          if original > 0 and uleb_size(value.value) > original { return null }
        }
      } else if attr.name == AT_RANGES {
        if decl.tag != TAG_LEXICAL_BLOCK and decl.tag != TAG_INLINED_SUBROUTINE { keep = true }
      } else if attr.name == AT_ENTRY_PC {
        if attr.form != FORM_ADDR or value.value != 0 { keep = true }
      } else if attr.name == AT_CONST_VALUE {
        if decl.tag == TAG_VARIABLE { keep = true }
      }
      if attr.form == FORM_BLOCK or attr.form == FORM_BLOCK1 or attr.form == FORM_BLOCK2 or attr.form == FORM_BLOCK4 or attr.form == FORM_EXPRLOC {
        if is_expr_attr(attr.name, attr.form) {
          let scanned = scan_expr(unit, value.block_start, value.block_len, info.addr_size, info.fmt)
          match scanned {
            Ok(result) => {
              if result.value != 0 and decl.tag == TAG_VARIABLE { keep = true }
            }
            Err(_) => { return null }
          }
        }
      }
    }
    let parent = if stack.is_empty() { -1 } else { stack[stack.len() - 1] }
    let index = records.len()
    records += [DieRec(start: start, end: pos, parent: parent, depth: stack.len(), tag: decl.tag, low_zero: low_zero, has_high_pc: has_high, keep: keep, refs: refs)]
    if stack.is_empty() { root = index }
    if decl.children { stack += [index] }
  }
  if !stack.is_empty() or root < 0 { return null }
  records[root].end = unit.len()
  if records[root].start != info.header_size { return null }

  var live_keep = [record.keep for record in records]
  var reverse = records.len()
  while reverse > 0 {
    reverse -= 1
    if live_keep[reverse] {
      let parent = records[reverse].parent
      if parent >= 0 { live_keep[parent] = true }
    }
  }
  var dead: List[Range] = []
  for index, record in records {
    if index == root { continue }
    if record.tag == TAG_SUBPROGRAM and record.depth > 0 and record.low_zero and record.has_high_pc and !live_keep[index] {
      dead += [Range(start: record.start, end: record.end)]
    }
  }
  # Only outermost dead ranges can be skipped.
  var outermost: List[Range] = []
  var covered = 0
  for item in dead {
    if item.start >= covered {
      outermost += [item]
      covered = item.end
    } else if item.end > covered {
      let last = outermost.len() - 1
      outermost[last] = Range(start: outermost[last].start, end: item.end)
      covered = item.end
    }
  }
  var changed = true
  while changed {
    changed = false
    var next_ranges: List[Range] = []
    for item in outermost {
      var needed = false
      for record in records {
        if record.start >= item.start and record.start < item.end { continue }
        for target in record.refs {
          if target >= item.start and target < item.end { needed = true }
        }
      }
      if needed { changed = true } else { next_ranges += [item] }
    }
    outermost = next_ranges
  }
  ScanResult(records: records, dead: outermost, extra: extra, table: table)
}

pure encode_abbrev_table(table: Table) -> List[Int] {
  var out: List[Int] = []
  var code = 1
  while code < table.decls.len() {
    let decl = table.decls[code]
    out += uleb_bytes(code)
    out += uleb_bytes(decl.tag)
    out += [if decl.children { 1 } else { 0 }]
    for attr in decl.attrs {
      if attr.out == OMIT { continue }
      out += uleb_bytes(attr.name)
      out += uleb_bytes(attr.out)
      if attr.form == FORM_IMPLICIT_CONST { out += attr.implicit }
    }
    out += [0, 0]
    code += 1
  }
  out += [0]
  out
}

pure rewrite_unit(data: Bytes, info: UnitInfo, scan: ScanResult, abbrev_offset: Int) -> Rewritten? {
  let unit = data.slice(info.start, length: info.size)
  let table = scan.table
  var out: List[Int] = ints_of(unit, 0, info.header_size)
  var pos = info.header_size
  var die_offsets: Map[Int] = {}
  var patches: List[Patch] = []
  var dead_at = 0
  let dead = scan.dead
  var root_written = false
  while pos < unit.len() {
    if dead_at < dead.len() and pos == dead[dead_at].start {
      pos = dead[dead_at].end
      dead_at += 1
      continue
    }
    let start = pos
    let code_step = read_uleb(unit, pos)
    if code_step == null { return null }
    let code = code_step ?? Span(value: 0, next: pos)
    pos = code.next
    die_offsets[f"{start}"] = out.len()
    if code.value == 0 {
      out += [0]
      continue
    }
    if code.value >= table.decls.len() { return null }
    let decl = table.decls[code.value]
    if start == info.header_size {
      if decl.tag != TAG_COMPILE_UNIT { return null }
      root_written = true
    }
    out += uleb_bytes(code.value)
    for attr in decl.attrs {
      let attr_at = pos
      let fv = read_form(unit, pos, attr.form, info.addr_size, info.fmt, attr.name)
      if fv == null { return null }
      let value = fv ?? FormValue(next: pos, value: 0, block_start: pos, block_len: 0)
      pos = value.next
      if attr.out == OMIT { continue }
      let is_ref = attr.form == FORM_REF1 or attr.form == FORM_REF2 or attr.form == FORM_REF4 or attr.form == FORM_REF8 or attr.form == FORM_REF_UDATA
      if is_ref or attr.out == FORM_REF1 or attr.out == FORM_REF2 or attr.out == FORM_REF4 or attr.out == FORM_REF8 or attr.out == FORM_REF_UDATA {
        let target = value.value
        if target < 0 or target > unit.len() { return null }
        if attr.out == FORM_REF_UDATA {
          if target < attr_at {
            let mapped = die_offsets.get(f"{target}") ?? -1
            if mapped < 0 { return null }
            out += uleb_bytes(mapped)
          } else {
            let pos_now = out.len()
            let span_bound = pos_now + (target - attr_at) * 5
            let cu_bound = target + scan.extra
            let bound = smaller(span_bound, cu_bound)
            let size = uleb_size(bound)
            if size > 5 { return null }
            out += [0 for _ in range(size)]
            patches += [Patch(offset: pos_now, size: size, target: target, leb: true)]
          }
        } else {
          let width = width_of(attr.out, info.addr_size, info.fmt)
          if width <= 0 { return null }
          let pos_now = out.len()
          out += [0 for _ in range(width)]
          patches += [Patch(offset: pos_now, size: width, target: target, leb: false)]
        }
        continue
      }
      if attr.out == FORM_UDATA and attr.form != FORM_UDATA {
        out += uleb_bytes(value.value)
        continue
      }
      out += ints_of(unit, attr_at, pos)
    }
  }
  if dead_at != dead.len() or pos != unit.len() or !root_written { return null }
  die_offsets[f"{unit.len()}"] = out.len()
  for patch in patches {
    let mapped = die_offsets.get(f"{patch.target}") ?? -1
    if mapped < 0 { return null }
    if patch.leb {
      if patch.size < 5 and mapped.word_shr(patch.size * 7) != 0 { return null }
      var rest = mapped
      var at = 0
      while at < patch.size {
        let chunk = rest.word_and(127)
        rest = rest.word_shr(7)
        out[patch.offset + at] = if at == patch.size - 1 { chunk } else { chunk.word_or(128) }
        at += 1
      }
    } else {
      let width = patch.size
      if width < 8 and mapped.word_shr(width * 8) != 0 { return null }
      var at = 0
      while at < width {
        out[patch.offset + at] = mapped.word_shr(at * 8).word_and(255)
        at += 1
      }
    }
  }
  let length = out.len() - info.len_size
  if info.fmt == 4 {
    if length >= 4294967280 { return null }
    var at = 0
    while at < 4 {
      out[at] = length.word_shr(at * 8).word_and(255)
      at += 1
    }
  } else {
    var at = 0
    while at < 4 {
      out[at] = 4294967295.word_shr(at * 8).word_and(255)
      at += 1
    }
    at = 0
    while at < 8 {
      out[4 + at] = length.word_shr(at * 8).word_and(255)
      at += 1
    }
  }
  if abbrev_offset < 0 { return null }
  if info.fmt == 4 and abbrev_offset > 4294967295 { return null }
  var at = 0
  while at < info.fmt {
    out[info.abbrev_pos + at] = abbrev_offset.word_shr(at * 8).word_and(255)
    at += 1
  }
  let packed = bytes.from_ints(out)
  match packed {
    Ok(data) => Rewritten(bytes: data, size: data.len()),
    Err(_) => null
  }
}

pure chunk_data(resolution: plan.Resolution, layout: plan.Layout, name: Str, parse_units: Bool = false) -> Result[ChunkData?, failure.LinkError] {
  for chunk in layout.chunks {
    if chunk.name != name { continue }
    var pieces: List[PieceBytes] = []
    var parts: List[Bytes] = []
    var cursor = 0
    for piece in chunk.pieces {
      if piece.offset > cursor {
        parts += [bytes.zero(piece.offset - cursor) ?? b""]
        cursor = piece.offset
      }
      let relocated = apply.relocated(resolution, layout, piece.object, piece.section)?
      let parsed = if parse_units { all_units(relocated) } else { [] }
      let valid = if parse_units { parsed != null } else { true }
      let units = parsed ?? []
      let movable = valid and supports_compaction(units, relocated.len())
      pieces += [PieceBytes(object: piece.object, section: piece.section, offset: piece.offset, data: relocated, units: units, units_ok: valid, movable: movable)]
      parts += [relocated]
      cursor = piece.offset + relocated.len()
    }
    if chunk.size > cursor { parts += [bytes.zero(chunk.size - cursor) ?? b""] }
    return Ok(ChunkData(data: bytes.concat(parts), pieces: pieces))
  }
  Ok(null)
}

pure patched_offsets(data: Bytes, moved: Map[Int]) -> Bytes? {
  var out = ints_of(data, 0, data.len())
  var pos = 0
  while pos < data.len() {
    if !has_bytes(data, pos, 4) { return null }
    let first = read_le(data, pos, 4)
    var fmt = 4
    var len_size = 4
    var length = first
    if first == 4294967295 {
      if !has_bytes(data, pos, 12) { return null }
      fmt = 8
      len_size = 12
      length = read_le(data, pos + 4, 8)
    }
    if length <= 0 or length > 4294967295 { return null }
    let size = len_size + length
    if size <= len_size or size > data.len() - pos { return null }
    if !has_bytes(data, pos + len_size, 2) { return null }
    let field = pos + len_size + 2
    if !has_bytes(data, field, fmt) { return null }
    let old = read_le(data, field, fmt)
    match moved.get(f"{old}") {
      Ok(updated) => {
        var at = 0
        while at < fmt {
          out[field + at] = updated.word_shr(at * 8).word_and(255)
          at += 1
        }
      }
      Err(_) => ()
    }
    pos += size
  }
  match bytes.from_ints(out) {
    Ok(result) => result,
    Err(_) => null
  }
}

pure repack(layout: plan.Layout, chunks: List[plan.Chunk]) -> plan.Layout {
  var placed = chunks
  var cursor = 0
  for chunk in placed {
    if chunk.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
    if chunk.kind == abi.SHT_NOBITS { continue }
    if chunk.offset + chunk.size > cursor { cursor = chunk.offset + chunk.size }
  }
  for index, chunk in placed {
    if chunk.flags.word_and(abi.SHF_ALLOC) != 0 { continue }
    let at = aligned(cursor, chunk.align)
    placed[index].offset = at
    if chunk.kind != abi.SHT_NOBITS { cursor = at + chunk.size }
  }
  {...layout, chunks: placed, file_size: cursor}
}

type AbbrevShift = {old_start: Int, old_end: Int, delta: Int}

pure abbrev_pos_of(unit: UnitInfo) -> Int {
  if unit.version >= 5 { unit.len_size + 4 } else { unit.len_size + 2 }
}

pure shift_for(shifts: List[AbbrevShift], old: Int) -> Int? {
  for item in shifts {
    if old >= item.old_start and old < item.old_end { return item.delta }
  }
  null
}

## Compacts the debug units of an image layout. On input it cannot rewrite the layout is returned unchanged.
export pure compact(resolution: plan.Resolution, layout: plan.Layout) -> Result[Compaction, failure.LinkError] {
  let unchanged = Compaction(layout: layout, moved: [], changed: false)
  if layout.ordered { return Ok(unchanged) }
  let info_got = chunk_data(resolution, layout, INFO_SECTION, true)?
  if info_got == null { return Ok(unchanged) }
  let info = info_got ?? ChunkData(data: b"", pieces: [])
  if info.pieces.is_empty() { return Ok(unchanged) }
  for piece in info.pieces {
    if !piece.units_ok { return Ok(unchanged) }
  }
  let abbrev_got = chunk_data(resolution, layout, ABBREV_SECTION)?
  if abbrev_got == null { return Ok(unchanged) }
  let abbrev = abbrev_got ?? ChunkData(data: b"", pieces: [])
  var fixed_pieces: List[PieceBytes] = []
  var movable_pieces: List[ScannedPiece] = []
  var total_count: Map[Int] = {}
  var movable_count: Map[Int] = {}
  for piece in info.pieces {
    let key = f"{piece.object}"
    total_count[key] = (total_count.get(key) ?? 0) + 1
    var supported = piece.movable
    var scans: List[ScanResult] = []
    if supported {
      for unit in piece.units {
        let scanned = scan_unit(piece.data, unit, abbrev.data)
        if scanned == null { supported = false } else { scans += [scanned ?? ScanResult(records: [], dead: [], extra: 0, table: Table(decls: [], found: false))] }
      }
      if scans.len() != piece.units.len() { supported = false }
    }
    if supported {
      movable_pieces += [ScannedPiece(piece: piece, scans: scans)]
      movable_count[key] = (movable_count.get(key) ?? 0) + 1
    } else {
      fixed_pieces += [piece]
    }
  }
  if movable_pieces.is_empty() { return Ok(unchanged) }
  var movable_objects: Map[Bool] = {}
  for key in total_count.keys()? {
    if (movable_count.get(key) ?? 0) == (total_count.get(key) ?? 0) and (total_count.get(key) ?? 0) > 0 {
      movable_objects[key] = true
    }
  }
  let info32 = [item for item in movable_pieces if item.piece.units.len() > 0 and item.piece.units[0].fmt == 4]
  let info64 = [item for item in movable_pieces if item.piece.units.len() == 0 or item.piece.units[0].fmt != 4]
  let movable_order = info32 + info64
  var abbrev_out: List[Int] = []
  var shifts: List[AbbrevShift] = []
  for piece in abbrev.pieces {
    let old_start = piece.offset
    let old_end = piece.offset + piece.data.len()
    let new_start = abbrev_out.len()
    if f"{piece.object}" not in movable_objects {
      abbrev_out += ints_of(piece.data, 0, piece.data.len())
      shifts += [AbbrevShift(old_start: old_start, old_end: old_end, delta: new_start - old_start)]
    }
  }

  var info_out: List[Int] = []
  var moved: List[debug_index.Moved] = []

  for piece in fixed_pieces {
    let base = info_out.len()
    info_out += ints_of(piece.data, 0, piece.data.len())
    for unit in piece.units {
      let fmt = if unit.len_size == 12 { 8 } else { 4 }
      let field = unit.start + abbrev_pos_of(unit)
      let old_abbrev = read_le(piece.data, field, fmt)
      let delta = shift_for(shifts, old_abbrev)
      if delta != null {
        let updated = old_abbrev + (delta ?? 0)
        if fmt == 4 and (updated < 0 or updated > 4294967295) { return Ok(unchanged) }
        var at = 0
        while at < fmt {
          info_out[base + field + at] = updated.word_shr(at * 8).word_and(255)
          at += 1
        }
      } else if old_abbrev != 0 {
        return Ok(unchanged)
      }
      moved += [debug_index.Moved(old: piece.offset + unit.start, offset: base + unit.start, size: unit.size)]
    }
  }

  for item in movable_order {
    let piece = item.piece
    for index, unit in piece.units {
      let scan = item.scans[index]
      let new_abbrev_offset = abbrev_out.len()
      abbrev_out += encode_abbrev_table(scan.table)
      let base = info_out.len()
      let rewritten = rewrite_unit(piece.data, unit, scan, new_abbrev_offset)
      if rewritten == null { return Ok(unchanged) }
      let out_bytes = rewritten ?? Rewritten(bytes: b"", size: 0)
      info_out += ints_of(out_bytes.bytes, 0, out_bytes.bytes.len())
      moved += [debug_index.Moved(old: piece.offset + unit.start, offset: base, size: out_bytes.size)]
    }
  }

  let info_bytes = bytes.from_ints(info_out) ?? b""
  let abbrev_bytes = bytes.from_ints(abbrev_out) ?? b""
  var offset_map: Map[Int] = {}
  for item in moved { offset_map[f"{item.old}"] = item.offset }

  var chunks = layout.chunks
  var before = 0
  var after = 0
  var replaced: List[Str] = [INFO_SECTION, ABBREV_SECTION, ARANGES_SECTION, PUBNAMES_SECTION, PUBTYPES_SECTION]
  for index, chunk in chunks {
    if chunk.name not in replaced { continue }
    if chunk.name == INFO_SECTION {
      before += chunk.size
      after += info_bytes.len()
      chunks[index] = {...chunk, contents: info_bytes, size: info_bytes.len()}
    } else if chunk.name == ABBREV_SECTION {
      before += chunk.size
      after += abbrev_bytes.len()
      chunks[index] = {...chunk, contents: abbrev_bytes, size: abbrev_bytes.len()}
    } else {
      let got = chunk_data(resolution, layout, chunk.name)?
      if got == null { continue }
      let data = (got ?? ChunkData(data: b"", pieces: [])).data
      if data.len() == 0 { continue }
      let patched = patched_offsets(data, offset_map)
      if patched == null { return Ok(unchanged) }
      let patched_bytes = patched ?? b""
      before += chunk.size
      after += patched_bytes.len()
      chunks[index] = {...chunk, contents: patched_bytes, size: patched_bytes.len()}
    }
  }
  if after >= before { return Ok(unchanged) }
  Ok(Compaction(layout: repack(layout, chunks), moved: moved, changed: true))
}
