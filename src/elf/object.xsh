##! Reads and validates one ELF64 little-endian relocatable object.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.elf.fields
use src.codec.inflate
use src.codec.zstd
use src.elf.names

## One section header field set.
export type Header = {name: Int, kind: Int, flags: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

## The section count and the section name table index, after extended numbering.
export type Numbering = {count: Int, names_index: Int}

## Size of an ELF64 file header.
export const HEADER_SIZE = 64
## Size of an ELF64 section header.
export const SECTION_HEADER_SIZE = 64
## Size of an ELF64 symbol table entry.
export const SYMBOL_SIZE = 24
## Size of an ELF64 RELA entry.
export const RELA_SIZE = 24
## The section group flag for COMDAT groups.
export const GRP_COMDAT = 1
## The SHT_CREL section type.
export const SHT_CREL = 1073741844
## The largest unsigned 32-bit value.
export const U32_MAX = 4294967295

## A slice of data within its bounds, or a malformed failure.
export pure slice_of(name: Str, data: Bytes, offset: Int, size: Int, what: Str) -> Result[Bytes, failure.LinkError] {
  if offset < 0 or size < 0 or offset > data.len() or size > data.len() - offset {
    return Err(failure.malformed(name, f"{what} lies outside the file"))
  }
  Ok(data.slice(offset, length: size))
}

## A NUL-terminated string from a string table, decoded through the name escaping.
export pure text_at(name: Str, table: Bytes, offset: Int) -> Result[Str, failure.LinkError] {
  if offset == 0 { return Ok("") }
  if offset < 0 or offset >= table.len() { return Err(failure.malformed(name, "a name lies outside its string table")) }
  let end = table.find(b"\0", start: offset)
  if end == null { return Err(failure.malformed(name, "a name is not terminated")) }
  Ok(names.decode(table[offset..end]))
}

## The header fields at at.
export pure header_at(name: Str, data: Bytes, at: Int) -> Result[Header, failure.LinkError] {
  Ok(Header(
    name: fields.u32(name, data, at)?,
    kind: fields.u32(name, data, at + 4)?,
    flags: fields.u64(name, data, at + 8)?,
    offset: fields.u64(name, data, at + 24)?,
    size: fields.u64(name, data, at + 32)?,
    link: fields.u32(name, data, at + 40)?,
    info: fields.u32(name, data, at + 44)?,
    align: fields.u64(name, data, at + 48)?,
    entry_size: fields.u64(name, data, at + 56)?,
  ))
}

## The machine of an ELF64 little-endian relocatable object.
export pure machine_of(name: Str, data: Bytes) -> Result[request.Machine, failure.LinkError] {
  if data.len() < HEADER_SIZE or !data.starts_with(b"\x7fELF") { return Err(failure.malformed(name, "not an ELF file")) }
  if data.byte_at(4) != 2 or data.byte_at(5) != 1 { return Err(failure.unsupported(f"{name}: not ELF64 little-endian")) }
  if fields.u16(name, data, 16)? != 1 { return Err(failure.unsupported(f"{name}: not a relocatable object")) }
  let machine = fields.u16(name, data, 18)?
  if machine == 62 { return Ok(request.Amd64) }
  if machine == 183 { return Ok(request.Arm64) }
  Err(failure.unsupported(f"{name}: machine {machine}"))
}

# When e_shnum is 0 the count is the size of section 0, and when e_shstrndx is SHN_XINDEX the index is its link.
## The section count and name table index, handling extended numbering.
export pure numbering(name: Str, data: Bytes, table_offset: Int, limits: request.Limits) -> Result[Numbering, failure.LinkError] {
  let count = fields.u16(name, data, 60)?
  let names_index = fields.u16(name, data, 62)?
  if count != 0 and names_index != abi.SHN_XINDEX { return Ok(Numbering(count: count, names_index: names_index)) }
  if table_offset == 0 { return Err(failure.malformed(name, "the file has no section header table")) }
  let first = header_at(name, slice_of(name, data, table_offset, SECTION_HEADER_SIZE, "the section header table")?, 0)?
  let total = if count == 0 { first.size } else { count }
  if total <= 0 { return Err(failure.malformed(name, "the section count is zero")) }
  Ok(Numbering(count: total, names_index: if names_index == abi.SHN_XINDEX { first.link } else { names_index }))
}

# The symbol table as columns; same validation as the record reader.
pure read_symbol_columns(name: Str, table: Bytes, strings: Bytes, section_count: Int, extended: Bytes?) -> Result[object.SymbolColumns, failure.LinkError] {
  if table.len() % SYMBOL_SIZE != 0 { return Err(failure.malformed(name, "symbol table size is not a multiple of 24")) }
  var names: List[Str] = []
  var values: List[Int] = []
  var sizes: List[Int] = []
  var flags: List[Int] = []
  var sections: List[Int] = []
  for index in range(table.len() / SYMBOL_SIZE) {
    let at = index * SYMBOL_SIZE
    let info = table.byte_at(at + 4) ?? 0
    let other = table.byte_at(at + 5) ?? 0
    let section = bytes.read_le(table, 2, at + 6) ?? 0
    var tag = 3
    var payload = section
    if section == abi.SHN_UNDEF {
      tag = 0
      payload = -1
    } else if section == abi.SHN_ABS {
      tag = 1
      payload = -1
    } else if section == abi.SHN_COMMON {
      tag = 2
      payload = -1
    } else if section == abi.SHN_XINDEX {
      if extended == null { return Err(failure.malformed(name, f"symbol {index} has an extended section index and the object has no SHT_SYMTAB_SHNDX")) }
      let real = fields.u32(name, extended ?? b"", index * 4)?
      if real == 0 or real >= section_count { return Err(failure.malformed(name, f"symbol {index} names extended section {real}")) }
      payload = real
    } else if section >= abi.SHN_LORESERVE or section >= section_count {
      return Err(failure.malformed(name, f"symbol {index} names section {section}"))
    }
    names += [text_at(name, strings, bytes.read_le(table, 4, at) ?? -1)?]
    values += [bytes.read_le(table, 8, at + 8) ?? 0]
    sizes += [bytes.read_le(table, 8, at + 16) ?? 0]
    flags += [info / 16 + (info % 16) * 16 + (other % 4) * 256 + (if other.word_and(128) != 0 { 1024 } else { 0 }) + tag * 2048]
    sections += [payload]
  }
  Ok(object.SymbolColumns(names: names, values: values, sizes: sizes, flags: flags, sections: sections))
}

# The relocation table as columns; same validation as the record reader.
pure read_relocation_columns(name: Str, table: Bytes, symbol_count: Int, target_size: Int) -> Result[object.RelocationColumns, failure.LinkError] {
  if table.len() % RELA_SIZE != 0 { return Err(failure.malformed(name, "relocation table size is not a multiple of 24")) }
  var offsets: List[Int] = []
  var kinds: List[Int] = []
  var symbols: List[Int] = []
  var addends: List[Int] = []
  for index in range(table.len() / RELA_SIZE) {
    let at = index * RELA_SIZE
    let offset = bytes.read_le(table, 8, at) ?? 0
    let kind = bytes.read_le(table, 4, at + 8) ?? 0
    let symbol = bytes.read_le(table, 4, at + 12) ?? 0
    let addend = bytes.read_le(table, 8, at + 16) ?? 0
    if symbol >= symbol_count { return Err(failure.malformed(name, f"relocation {index} names symbol {symbol}")) }
    if offset < 0 or offset > target_size { return Err(failure.malformed(name, f"relocation {index} lies outside its section")) }
    offsets += [offset]
    kinds += [kind]
    symbols += [symbol]
    addends += [addend]
  }
  Ok(object.RelocationColumns(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends))
}

## A decoded LEB128 value and the position after it.
export type Leb = {value: Int, next: Int}

## A decoded CREL unsigned LEB128 value.
export pure crel_uleb(name: Str, table: Bytes, at: Int, what: Str) -> Result[Leb, failure.LinkError] {
  var value = 0
  var position = at
  var shift = 0
  var count = 0
  loop {
    let byte = table.byte_at(position)
    if byte == null { return Err(failure.malformed(name, f"{what} is truncated")) }
    let octet = byte ?? 0
    position += 1
    count += 1
    if count > 10 { return Err(failure.malformed(name, f"{what} is too long")) }
    if shift < 64 { value = value.word_or(octet.word_and(127).word_shl(shift)) }
    shift += 7
    if octet.word_and(128) == 0 { return Ok(Leb(value: value, next: position)) }
  }
  Err(failure.malformed(name, f"{what} is truncated"))
}

## A decoded CREL signed LEB128 value.
export pure crel_sleb(name: Str, table: Bytes, at: Int, what: Str) -> Result[Leb, failure.LinkError] {
  var value = 0
  var position = at
  var shift = 0
  var count = 0
  loop {
    let byte = table.byte_at(position)
    if byte == null { return Err(failure.malformed(name, f"{what} is truncated")) }
    let octet = byte ?? 0
    position += 1
    count += 1
    if count > 10 { return Err(failure.malformed(name, f"{what} is too long")) }
    if shift < 64 { value = value.word_or(octet.word_and(127).word_shl(shift)) }
    shift += 7
    if octet.word_and(128) == 0 {
      if shift < 64 {
        let missing = 64 - shift
        return Ok(Leb(value: value.word_shl(missing).word_sar(missing), next: position))
      }
      return Ok(Leb(value: value, next: position))
    }
  }
  Err(failure.malformed(name, f"{what} is truncated"))
}

# Smallest and largest signed 64-bit integers, as value-bit patterns.
const I64_MIN = -9223372036854775807 - 1
const I64_MAX = 9223372036854775807

## a + b when the sum fits in 64 signed bits.
export pure add_signed(a: Int, b: Int) -> Int? {
  if b > 0 and a > I64_MAX - b { return null }
  if b < 0 and a < I64_MIN - b { return null }
  a + b
}

## Decodes a SHT_CREL table into ordinary relocation columns. Nothing in table is trusted.
export pure read_crel(name: Str, table: Bytes, symbol_count: Int, target_size: Int, limit: Int) -> Result[object.RelocationColumns, failure.LinkError] {
  if table.is_empty() { return Err(failure.malformed(name, "the CREL header is empty")) }
  let header = crel_uleb(name, table, 0, "the CREL header")?
  if header.value < 0 { return Err(failure.malformed(name, "the CREL header is too large")) }
  let remaining = header.value.word_shr(3)
  let scale = header.value.word_and(3)
  let has_addends = header.value.word_and(4) != 0
  let flags_count = if has_addends { 3 } else { 2 }
  if remaining > limit { return Err(failure.LinkError.Limit(limit: "relocations", message: f"{name}: too many relocations")) }
  if remaining > table.len() - header.next { return Err(failure.malformed(name, "a CREL record is truncated")) }
  var position = header.next
  var offset = 0
  var kind = 0
  var symbol = 0
  var addend = 0
  var offsets: List[Int] = []
  var kinds: List[Int] = []
  var symbols: List[Int] = []
  var addends: List[Int] = []
  for index in range(remaining) {
    let byte = table.byte_at(position)
    if byte == null { return Err(failure.malformed(name, f"CREL relocation {index} is truncated")) }
    let flags = byte ?? 0
    position += 1
    var delta = 0
    if flags.word_and(128) != 0 {
      let wide = crel_uleb(name, table, position, f"the offset of CREL relocation {index}")?
      position = wide.next
      if wide.value < 0 { return Err(failure.malformed(name, f"relocation {index} is out of range")) }
      let shifted = wide.value.word_shl(7 - flags_count)
      if shifted < 0 { return Err(failure.malformed(name, f"relocation {index} is out of range")) }
      delta = shifted.word_or(flags.word_and(127).word_shr(flags_count))
    } else {
      delta = flags.word_shr(flags_count)
    }
    let step = delta.word_shl(scale)
    if delta < 0 or step < 0 or offset > target_size - step {
      return Err(failure.malformed(name, f"relocation {index} lies outside its section"))
    }
    offset += step
    if flags.word_and(1) != 0 {
      let part = crel_sleb(name, table, position, f"the symbol delta of CREL relocation {index}")?
      position = part.next
      if part.value < -U32_MAX or part.value > U32_MAX { return Err(failure.malformed(name, f"relocation {index} names symbol out of range")) }
      let next = symbol + part.value
      if next < 0 or next > U32_MAX { return Err(failure.malformed(name, f"relocation {index} names symbol out of range")) }
      symbol = next
    }
    if flags.word_and(2) != 0 {
      let part = crel_sleb(name, table, position, f"the type delta of CREL relocation {index}")?
      position = part.next
      if part.value < -U32_MAX or part.value > U32_MAX { return Err(failure.malformed(name, f"relocation {index} has a type out of range")) }
      let next = kind + part.value
      if next < 0 or next > U32_MAX { return Err(failure.malformed(name, f"relocation {index} has a type out of range")) }
      kind = next
    }
    if has_addends and flags.word_and(4) != 0 {
      let part = crel_sleb(name, table, position, f"the addend delta of CREL relocation {index}")?
      position = part.next
      let next = add_signed(addend, part.value)
      if next == null { return Err(failure.malformed(name, f"relocation {index} has an addend out of range")) }
      addend = next ?? 0
    }
    if symbol >= symbol_count { return Err(failure.malformed(name, f"relocation {index} names symbol {symbol}")) }
    offsets += [offset]
    kinds += [kind]
    symbols += [symbol]
    addends += [addend]
  }
  Ok(object.RelocationColumns(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends))
}

# The signature is the name of symbol info; a section symbol stands for the name of its section.
pure read_group(name: Str, index: Int, sections: List[object.Section], symbols: object.SymbolColumns, symbol_table: Int?) -> Result[object.Group, failure.LinkError] {
  let section = sections[index]
  if section.link != symbol_table { return Err(failure.malformed(name, f"group section {index} names a missing symbol table")) }
  if section.size < 4 or section.size % 4 != 0 { return Err(failure.malformed(name, f"group section {index} has size {section.size}")) }
  if section.info >= object.symbol_count(symbols) { return Err(failure.malformed(name, f"group section {index} names symbol {section.info}")) }
  let flags = fields.u32(name, section.data, 0)?
  if flags != 0 and flags != GRP_COMDAT { return Err(failure.unsupported(f"{name}: section group flags {flags}")) }
  var members: List[Int] = []
  for at in range(1, section.size / 4) {
    let member = fields.u32(name, section.data, at * 4)?
    if member == 0 or member >= sections.len() or member == index { return Err(failure.malformed(name, f"group section {index} names section {member}")) }
    members += [member]
  }
  let symbol = object.symbol_at(symbols, section.info)
  let signature = match symbol.place {
    object.InSection(target) => if symbol.kind == abi.STT_SECTION { sections[target].name } else { symbol.name }
    else => symbol.name
  }
  if signature == "" { return Err(failure.malformed(name, f"group section {index} has no signature")) }
  Ok(object.Group(signature: signature, comdat: flags == GRP_COMDAT, members: members))
}

## Whether value is a positive power of two.
export pure power_of_two(value: Int) -> Bool {
  value > 0 and value.word_and(value - 1) == 0
}

# What a compressed section holds once expanded: its bytes and the alignment its header records.
## A decompressed section's contents and alignment.
export type Expanded = {data: Bytes, align: Int}

const ELFCOMPRESS_ZLIB = 1
const ELFCOMPRESS_ZSTD = 2
const COMPRESSION_HEADER_SIZE = 24
# DEFLATE cannot expand a stream more than 1032 times.
const MOST_EXPANSION = 1032

# Expands a section with SHF_COMPRESSED. The relocations of the section count offsets in the expanded bytes.
## Expands a compressed section, validating its header.
export pure expand(name: Str, section_name: Str, header: Header, contents: Bytes, limits: request.Limits) -> Result[Expanded, failure.LinkError] {
  if header.flags.word_and(abi.SHF_ALLOC) != 0 {
    return Err(failure.malformed(name, f"({section_name}): allocated section is compressed"))
  }
  if header.kind != abi.SHT_PROGBITS {
    return Err(failure.malformed(name, f"{section_name} is compressed and is not a plain section without SHF_ALLOC"))
  }
  let kind = fields.u32(name, contents, 0)?
  let size = fields.u64(name, contents, 8)?
  let align = fields.u64(name, contents, 16)?
  if kind != ELFCOMPRESS_ZLIB and kind != ELFCOMPRESS_ZSTD {
    return Err(failure.malformed(name, f"{section_name} has compression type {kind}"))
  }
  if align < 0 or (align != 0 and !power_of_two(align)) { return Err(failure.malformed(name, f"{section_name} has alignment {align}")) }
  let packed = contents.len() - COMPRESSION_HEADER_SIZE
  if size < 0 or size > limits.input_bytes or (kind == ELFCOMPRESS_ZLIB and size > packed * MOST_EXPANSION + 1) {
    return Err(failure.malformed(name, f"{section_name} claims {size} bytes from {packed} compressed"))
  }
  let payload = contents.slice(COMPRESSION_HEADER_SIZE)
  let label = f"{name}: {section_name}"
  let data = if kind == ELFCOMPRESS_ZSTD { zstd.decode(label, payload, size)? } else { inflate.zlib(label, payload, size)? }
  Ok(Expanded(data: data, align: if align == 0 { 1 } else { align }))
}

# Whether the reader turns the section's bytes into columns or names, which no later pass reads again.
pure table_section(kind: Int) -> Bool {
  kind == abi.SHT_SYMTAB or kind == abi.SHT_STRTAB or kind == abi.SHT_RELA or kind == abi.SHT_GROUP or kind == abi.SHT_SYMTAB_SHNDX or kind == SHT_CREL
}

## Parses one object. name is only used in messages. Nothing in data is trusted. A table section's bytes are left
## empty in the result; every other section owns its bytes, so the parsed object does not keep data alive.
export pure parse(name: Str, data: Bytes, limits: request.Limits) -> Result[object.Object, failure.LinkError] {
  let machine = machine_of(name, data)?
  let table_offset = fields.u64(name, data, 40)?
  if fields.u16(name, data, 58)? != SECTION_HEADER_SIZE { return Err(failure.malformed(name, "section header size is not 64")) }
  let numbered = numbering(name, data, table_offset, limits)?
  let count = numbered.count
  if count > limits.sections { return Err(failure.LinkError.Limit(limit: "sections", message: f"{name}: {count} sections")) }
  if numbered.names_index >= count { return Err(failure.malformed(name, "the section name table index is out of range")) }
  let table = slice_of(name, data, table_offset, count * SECTION_HEADER_SIZE, "the section header table")?
  let headers = [header_at(name, table, index * SECTION_HEADER_SIZE)? for index in range(count)]
  if headers[0].kind != abi.SHT_NULL { return Err(failure.malformed(name, "section 0 is not the null section")) }
  let names_header = headers[numbered.names_index]
  if numbered.names_index != 0 and names_header.kind != abi.SHT_STRTAB { return Err(failure.malformed(name, "the section name table is not a string table")) }
  let section_names = slice_of(name, data, names_header.offset, names_header.size, "the section name table")?

  var symbol_table: Int? = null
  var extended_table: Int? = null
  for index, header in headers {
    if header.kind == abi.SHT_SYMTAB {
      if symbol_table != null { return Err(failure.malformed(name, "two symbol tables")) }
      symbol_table = index
    }
    if header.kind == abi.SHT_SYMTAB_SHNDX {
      if extended_table != null { return Err(failure.malformed(name, "two extended section index tables")) }
      extended_table = index
    }
  }

  var sections: List[object.Section] = []
  for index, header in headers {
    if header.size < 0 { return Err(failure.malformed(name, f"section {index} has a negative size")) }
    if header.align != 0 and !power_of_two(header.align) { return Err(failure.malformed(name, f"section {index} has alignment {header.align}")) }
    let section_name = text_at(name, section_names, header.name)?
    if header.kind == abi.SHT_REL { return Err(failure.unsupported(f"{name}: relocations without addends")) }
    if header.kind == abi.SHT_SYMTAB and header.size / SYMBOL_SIZE > limits.symbols { return Err(failure.LinkError.Limit(limit: "symbols", message: f"{name}: too many symbols")) }
    # Section 0 carries the extended counts, and nothing else of it is used.
    let null_section = index == 0
    let raw = if null_section or header.kind == abi.SHT_NOBITS or header.kind == abi.SHT_NULL { b"" } else { slice_of(name, data, header.offset, header.size, f"section {index}")? }
    var contents = if raw.is_empty() { b"" } else { raw }
    var flags = header.flags
    var align = if header.align == 0 { 1 } else { header.align }
    var size = if null_section { 0 } else { header.size }
    if flags.word_and(abi.SHF_COMPRESSED) != 0 {
      let plain = expand(name, section_name, header, contents, limits)?
      contents = plain.data
      flags = flags.word_xor(abi.SHF_COMPRESSED)
      align = plain.align
      size = plain.data.len()
    } else if !contents.is_empty() and !table_section(header.kind) {
      # A view would keep the whole input file alive through every pass.
      contents = bytes.with_bytes(contents, 0, b"") ?? contents
    }
    sections += [object.Section(
      name: section_name,
      kind: header.kind,
      flags: flags,
      align: align,
      entry_size: header.entry_size,
      size: size,
      link: if null_section { 0 } else { header.link },
      info: if null_section { 0 } else { header.info },
      data: contents,
    )]
  }

  var symbols: object.SymbolColumns = object.SymbolColumns(names: [], values: [], sizes: [], flags: [], sections: [])
  var first_global = 0
  if symbol_table != null {
    let symtab = sections[symbol_table]
    if symtab.link == 0 or symtab.link >= count { return Err(failure.malformed(name, "the symbol string table index is out of range")) }
    if sections[symtab.link].kind != abi.SHT_STRTAB { return Err(failure.malformed(name, "the symbol string table is not a string table")) }
    var extended: Bytes? = null
    if extended_table != null {
      if sections[extended_table].link != symbol_table { return Err(failure.malformed(name, "the extended section index table names another symbol table")) }
      if sections[extended_table].size != symtab.size / SYMBOL_SIZE * 4 { return Err(failure.malformed(name, "the extended section index table does not match the symbol table")) }
      extended = sections[extended_table].data
    }
    symbols = read_symbol_columns(name, symtab.data, sections[symtab.link].data, count, extended)?
    first_global = symtab.info
    if first_global > object.symbol_count(symbols) { return Err(failure.malformed(name, "the first global symbol is out of range")) }
  } else if extended_table != null {
    return Err(failure.malformed(name, "extended section indices without a symbol table"))
  }

  let empty = object.empty_relocations()
  var relocations: List[object.RelocationColumns] = [empty for _ in range(count)]
  var groups: List[object.Group] = []
  for index, section in sections {
    if section.kind == abi.SHT_GROUP { groups += [read_group(name, index, sections, symbols, symbol_table)?] }
    if section.kind == SHT_CREL {
      if section.info >= count { return Err(failure.malformed(name, "a relocation section names a missing section")) }
      if section.link != symbol_table { return Err(failure.malformed(name, "a relocation section names a missing symbol table")) }
      let decoded = read_crel(name, section.data, object.symbol_count(symbols), sections[section.info].size, limits.relocations)?
      relocations[section.info] = if object.relocation_count(relocations[section.info]) == 0 { decoded } else { object.concat_relocations(relocations[section.info], decoded) }
      sections[index] = {...section, kind: abi.SHT_RELA}
      continue
    }
    if section.kind != abi.SHT_RELA { continue }
    if section.info >= count { return Err(failure.malformed(name, "a relocation section names a missing section")) }
    if section.link != symbol_table { return Err(failure.malformed(name, "a relocation section names a missing symbol table")) }
    if section.size / RELA_SIZE > limits.relocations { return Err(failure.LinkError.Limit(limit: "relocations", message: f"{name}: too many relocations")) }
    let table_columns = read_relocation_columns(name, section.data, object.symbol_count(symbols), sections[section.info].size)?
    relocations[section.info] = if object.relocation_count(relocations[section.info]) == 0 { table_columns } else { object.concat_relocations(relocations[section.info], table_columns) }
  }
  let is_rust = [section for section in sections if section.name == ".comment" and section.data.starts_with(b"rustc ")].len() > 0
  for index in range(sections.len()) {
    let section = sections[index]
    if section.kind != abi.SHT_NULL and table_section(section.kind) and !section.data.is_empty() {
      sections[index] = {...section, data: b""}
    }
  }
  Ok(object.Object(name: name, machine: machine, sections: sections, symbols: symbols, first_global: first_global, relocations: relocations, groups: groups, is_rust: is_rust))
}
