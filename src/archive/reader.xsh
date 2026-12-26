##! Reads a System V / GNU archive, including thin archives and BSD member names.
##! Donor: mold common/archive_file.rs.

use src.contracts.failure
use src.elf.fields
use src.elf.names as elfn

## One member. offset is the member header's offset in the archive, the value symbol indexes name.
## For a thin archive's member external is true, data is empty and the file named name holds the contents.
export type Member = {name: Str, offset: Int, size: Int, data: Bytes, external: Bool}

## One symbol of the archive's index and the header offset of the member that defines it.
export type Entry = {symbol: Str, member_offset: Int}

type Scan = {members: List[Member], index: Bytes?, wide: Bool}

const HEADER_SIZE = 60
const REGULAR_MAGIC = b"!<arch>\n"
const THIN_MAGIC = b"!<thin>\n"

pure field_text(data: Bytes, at: Int, width: Int) -> Str {
  elfn.decode(data.slice(at, length: width))
}

pure all_digits(text: Str) -> Bool {
  if text.byte_len() == 0 { return false }
  let raw = bytes.from_text(text)
  for index in range(raw.len()) {
    let byte = raw.byte_at(index) ?? 0
    if byte < 48 or byte > 57 { return false }
  }
  true
}

pure number(name: Str, text: Str, what: Str) -> Result[Int, failure.LinkError] {
  if !all_digits(text) { return Err(failure.malformed(name, f"{what} is not a decimal number")) }
  match text.parse_int() {
    Ok(value) => Ok(value)
    Err(_) => Err(failure.malformed(name, f"{what} is not a decimal number"))
  }
}

# The donor reads an offset or size field as its leading decimal digits, after leading white space, and ignores what
# follows them (`parse_decimal`, like atoi).
pure atoi(text: Str) -> Int? {
  let raw = elfn.encode(text)
  var index = 0
  while index < raw.len() and ((raw.byte_at(index) ?? 0) == 32 or ((raw.byte_at(index) ?? 0) >= 9 and (raw.byte_at(index) ?? 0) <= 13)) { index += 1 }
  var value = 0
  var digits = 0
  while index < raw.len() {
    let byte = raw.byte_at(index) ?? 0
    if byte < 48 or byte > 57 { break }
    if value > 1844674407370955161 { return null }
    value = value * 10 + (byte - 48)
    digits += 1
    index += 1
  }
  if digits == 0 { return null }
  value
}

# The name a "/123" header points to: from the offset up to "/\n" in the name table.
pure long_name(name: Str, table: Bytes?, digits: Str) -> Result[Str, failure.LinkError] {
  let parsed = atoi(digits)
  if parsed == null { return Err(failure.malformed(name, "a long name offset is not a decimal number")) }
  let at = parsed ?? 0
  if table == null { return Err(failure.malformed(name, "a long name has no name table")) }
  if at >= table.len() { return Err(failure.malformed(name, "a long name lies past its table")) }
  let end = table.find(b"\n", start: at)
  if end == null { return Err(failure.malformed(name, "a long name is not terminated")) }
  var stop = end
  if stop > at and table.byte_at(stop - 1) == 47 { stop = stop - 1 }
  Ok(elfn.decode(table[at..stop]))
}

pure strip_nuls(raw: Bytes) -> Bytes {
  var stop = raw.len()
  while stop > 0 and raw.byte_at(stop - 1) == 0 { stop = stop - 1 }
  raw[0..stop]
}

pure is_symdef(text: Str) -> Bool {
  text.starts_with("__.SYMDEF")
}

# Splits the archive into members and finds its index member. Nothing in data is trusted.
pure scan(name: Str, data: Bytes) -> Result[Scan, failure.LinkError] {
  var thin = false
  if data.starts_with(THIN_MAGIC) {
    thin = true
  } else if !data.starts_with(REGULAR_MAGIC) {
    return Err(failure.malformed(name, "not an archive"))
  }
  var members: List[Member] = []
  var index: Bytes? = null
  var wide = false
  var table: Bytes? = null
  var at = 8
  while at < data.len() {
    if data.len() - at < HEADER_SIZE { return Err(failure.malformed(name, "a member header is truncated")) }
    if data.slice(at + 58, length: 2) != b"\x60\n" { return Err(failure.malformed(name, "a member header does not end in the magic")) }
    let raw_name = field_text(data, at, 16).trim_end()
    let size = number(name, field_text(data, at + 48, 10).trim_end(), "a member size")?
    let body = at + HEADER_SIZE
    let special = raw_name == "/" or raw_name == "//" or raw_name == "/SYM64/"
    let inline = !thin or special
    if inline and size > data.len() - body { return Err(failure.malformed(name, "a member extends past the end of the archive")) }
    var contents = b""
    if inline { contents = data.slice(body, length: size) }
    if raw_name == "/" or raw_name == "/SYM64/" {
      if index == null {
        index = contents
        wide = raw_name == "/SYM64/"
      }
    } else if raw_name == "//" {
      if table == null { table = contents }
    } else {
      var member_name = raw_name
      var member_data = contents
      var member_size = size
      var skip = false
      if raw_name.starts_with("#1/") {
        if thin { return Err(failure.unsupported(f"{name}: BSD member names in a thin archive")) }
        let length = number(name, raw_name[3..], "a BSD name length")?
        if length > size { return Err(failure.malformed(name, "a BSD name extends past its member")) }
        member_name = elfn.decode(strip_nuls(contents.slice(0, length: length)))
        member_data = contents.slice(length)
        member_size = size - length
      } else if raw_name.starts_with("/") {
        member_name = long_name(name, table, raw_name[1..])?
      } else if raw_name.ends_with("/") {
        member_name = raw_name[0..raw_name.byte_len() - 1]
      }
      if is_symdef(member_name) { skip = true }
      if !skip {
        members += [Member(name: member_name, offset: at, size: member_size, data: member_data, external: thin)]
      }
    }
    var next = body
    if inline { next = body + size + size % 2 }
    if next > data.len() { next = data.len() }
    at = next
  }
  Ok(Scan(members: members, index: index, wide: wide))
}

## Lists the members in archive order. The index members and BSD symbol tables are not members.
export pure members(name: Str, data: Bytes) -> Result[List[Member], failure.LinkError] {
  Ok(scan(name, data)?.members)
}

## Reads the "/" or "/SYM64/" symbol index, or null when the archive has none. Every offset names a member.
export pure symbol_index(name: Str, data: Bytes) -> Result[List[Entry]?, failure.LinkError] {
  let found = scan(name, data)?
  let table = found.index
  if table == null { return Ok(null) }
  let width = if found.wide { 8 } else { 4 }
  if table.len() < width { return Err(failure.malformed(name, "the symbol index is truncated")) }
  let count = unpack(name, table, width, 0)?
  if count < 0 or count > (table.len() - width) / width { return Err(failure.malformed(name, "the symbol index count exceeds its member")) }
  var starts: Map[Bool] = {}
  for member in found.members { starts[f"{member.offset}"] = true }
  var entries: List[Entry] = []
  var cursor = width + count * width
  for position in range(count) {
    let offset = unpack(name, table, width, width + position * width)?
    if f"{offset}" not in starts { return Err(failure.malformed(name, "a symbol index offset is not a member")) }
    let end = table.find(b"\0", start: cursor)
    if end == null { return Err(failure.malformed(name, "a symbol index name is not terminated")) }
    entries += [Entry(symbol: elfn.decode(table[cursor..end]), member_offset: offset)]
    cursor = end + 1
  }
  Ok(entries)
}

pure unpack(name: Str, data: Bytes, width: Int, at: Int) -> Result[Int, failure.LinkError] {
  match bytes.unpack_be(data, width: width, offset: at) {
    Ok(value) => Ok(value)
    Err(_) => Err(failure.malformed(name, "the symbol index is truncated"))
  }
}
