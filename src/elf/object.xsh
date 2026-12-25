##! Reads and validates one ELF64 little-endian relocatable object.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.elf.fields

type Header = {name: Int, kind: Int, flags: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

const HEADER_SIZE = 64
const SECTION_HEADER_SIZE = 64
const SYMBOL_SIZE = 24
const RELA_SIZE = 24

pure slice_of(name: Str, data: Bytes, offset: Int, size: Int, what: Str) -> Result[Bytes, failure.LinkError] {
  if offset < 0 or size < 0 or offset > data.len() or size > data.len() - offset {
    return Err(failure.malformed(name, f"{what} lies outside the file"))
  }
  Ok(data.slice(offset, length: size))
}

pure text_at(name: Str, table: Bytes, offset: Int) -> Result[Str, failure.LinkError] {
  if offset >= table.len() and offset != 0 { return Err(failure.malformed(name, "a name lies outside its string table")) }
  if offset == 0 { return Ok("") }
  let end = table.find(b"\0", start: offset)
  if end == null { return Err(failure.malformed(name, "a name is not terminated")) }
  match table[offset..end].utf8() {
    Ok(text) => Ok(text)
    Err(_) => Err(failure.unsupported(f"{name}: a name that is not UTF-8"))
  }
}

pure header_at(name: Str, data: Bytes, at: Int) -> Result[Header, failure.LinkError] {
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

pure machine_of(name: Str, data: Bytes) -> Result[request.Machine, failure.LinkError] {
  if data.len() < HEADER_SIZE or !data.starts_with(b"\x7fELF") { return Err(failure.malformed(name, "not an ELF file")) }
  if data.byte_at(4) != 2 or data.byte_at(5) != 1 { return Err(failure.unsupported(f"{name}: not ELF64 little-endian")) }
  if fields.u16(name, data, 16)? != 1 { return Err(failure.unsupported(f"{name}: not a relocatable object")) }
  let machine = fields.u16(name, data, 18)?
  if machine == 62 { return Ok(request.Amd64) }
  if machine == 183 { return Ok(request.Arm64) }
  Err(failure.unsupported(f"{name}: machine {machine}"))
}

pure read_symbols(name: Str, table: Bytes, strings: Bytes, section_count: Int) -> Result[List[object.Symbol], failure.LinkError] {
  if table.len() % SYMBOL_SIZE != 0 { return Err(failure.malformed(name, "symbol table size is not a multiple of 24")) }
  var symbols: List[object.Symbol] = []
  for index in range(table.len() / SYMBOL_SIZE) {
    let at = index * SYMBOL_SIZE
    let info = table.byte_at(at + 4) ?? 0
    let section = fields.u16(name, table, at + 6)?
    if section == abi.SHN_XINDEX { return Err(failure.unsupported(f"{name}: extended section indices")) }
    let place = if section == abi.SHN_UNDEF {
      object.Undefined
    } else if section == abi.SHN_ABS {
      object.Absolute
    } else if section == abi.SHN_COMMON {
      object.Common
    } else {
      if section >= section_count { return Err(failure.malformed(name, f"symbol {index} names section {section}")) }
      object.InSection(section)
    }
    symbols += [object.Symbol(
      name: text_at(name, strings, fields.u32(name, table, at)?)?,
      value: fields.u64(name, table, at + 8)?,
      size: fields.u64(name, table, at + 16)?,
      bind: info / 16,
      kind: info % 16,
      visibility: (table.byte_at(at + 5) ?? 0) % 4,
      place: place,
    )]
  }
  Ok(symbols)
}

pure read_relocations(name: Str, table: Bytes, symbol_count: Int, target_size: Int) -> Result[List[object.Relocation], failure.LinkError] {
  if table.len() % RELA_SIZE != 0 { return Err(failure.malformed(name, "relocation table size is not a multiple of 24")) }
  var entries: List[object.Relocation] = []
  for index in range(table.len() / RELA_SIZE) {
    let at = index * RELA_SIZE
    let entry = object.Relocation(
      offset: fields.u64(name, table, at)?,
      kind: fields.u32(name, table, at + 8)?,
      symbol: fields.u32(name, table, at + 12)?,
      addend: fields.u64(name, table, at + 16)?,
    )
    if entry.symbol >= symbol_count { return Err(failure.malformed(name, f"relocation {index} names symbol {entry.symbol}")) }
    if entry.offset < 0 or entry.offset > target_size { return Err(failure.malformed(name, f"relocation {index} lies outside its section")) }
    entries += [entry]
  }
  Ok(entries)
}

pure power_of_two(value: Int) -> Bool {
  value > 0 and value.word_and(value - 1) == 0
}

## Parses one object. name is only used in messages. Nothing in data is trusted.
export pure parse(name: Str, data: Bytes, limits: request.Limits) -> Result[object.Object, failure.LinkError] {
  let machine = machine_of(name, data)?
  let table_offset = fields.u64(name, data, 40)?
  let count = fields.u16(name, data, 60)?
  let names_index = fields.u16(name, data, 62)?
  if fields.u16(name, data, 58)? != SECTION_HEADER_SIZE { return Err(failure.malformed(name, "section header size is not 64")) }
  if count == 0 or names_index == abi.SHN_XINDEX { return Err(failure.unsupported(f"{name}: extended section numbering")) }
  if count > limits.sections { return Err(failure.LinkError.Limit(limit: "sections", message: f"{name}: {count} sections")) }
  if names_index >= count { return Err(failure.malformed(name, "the section name table index is out of range")) }
  let table = slice_of(name, data, table_offset, count * SECTION_HEADER_SIZE, "the section header table")?
  let headers = [header_at(name, table, index * SECTION_HEADER_SIZE)? for index in range(count)]
  let section_names = slice_of(name, data, headers[names_index].offset, headers[names_index].size, "the section name table")?

  var sections: List[object.Section] = []
  var symbols: List[object.Symbol] = []
  var first_global = 0
  var symbol_table: Int? = null
  for index, header in headers {
    if header.size < 0 { return Err(failure.malformed(name, f"section {index} has a negative size")) }
    if header.align != 0 and !power_of_two(header.align) { return Err(failure.malformed(name, f"section {index} has alignment {header.align}")) }
    let contents = if header.kind == abi.SHT_NOBITS or header.kind == abi.SHT_NULL { b"" } else { slice_of(name, data, header.offset, header.size, f"section {index}")? }
    let section_name = text_at(name, section_names, header.name)?
    if header.kind == abi.SHT_GROUP { return Err(failure.unsupported(f"{name}: section groups")) }
    if header.kind == abi.SHT_REL { return Err(failure.unsupported(f"{name}: relocations without addends")) }
    if header.flags.word_and(abi.SHF_COMPRESSED) != 0 { return Err(failure.unsupported(f"{name}: compressed section {section_name}")) }
    if header.kind == abi.SHT_SYMTAB {
      if symbol_table != null { return Err(failure.malformed(name, "two symbol tables")) }
      symbol_table = index
      if header.link >= count { return Err(failure.malformed(name, "the symbol string table index is out of range")) }
      if header.size / SYMBOL_SIZE > limits.symbols { return Err(failure.LinkError.Limit(limit: "symbols", message: f"{name}: too many symbols")) }
      let strings = slice_of(name, data, headers[header.link].offset, headers[header.link].size, "the symbol string table")?
      symbols = read_symbols(name, contents, strings, count)?
      first_global = header.info
      if first_global > symbols.len() { return Err(failure.malformed(name, "the first global symbol is out of range")) }
    }
    sections += [object.Section(
      name: section_name,
      kind: header.kind,
      flags: header.flags,
      align: if header.align == 0 { 1 } else { header.align },
      entry_size: header.entry_size,
      size: header.size,
      link: header.link,
      info: header.info,
      data: contents,
    )]
  }

  var relocations: List[List[object.Relocation]] = [[] for _ in range(count)]
  for section in sections {
    if section.kind != abi.SHT_RELA { continue }
    if section.info >= count { return Err(failure.malformed(name, "a relocation section names a missing section")) }
    if section.link != symbol_table { return Err(failure.malformed(name, "a relocation section names a missing symbol table")) }
    if section.size / RELA_SIZE > limits.relocations { return Err(failure.LinkError.Limit(limit: "relocations", message: f"{name}: too many relocations")) }
    relocations[section.info] = relocations[section.info] + read_relocations(name, section.data, symbols.len(), sections[section.info].size)?
  }
  Ok(object.Object(name: name, machine: machine, sections: sections, symbols: symbols, first_global: first_global, relocations: relocations))
}
