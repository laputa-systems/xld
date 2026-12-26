##! Experimental parser that stores an ELF64 object's symbols and relocations in columnar form.
##! Mirrors `src/elf/object.xsh` and reuses its field-level helpers; the record reader stays the production path.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.elf.columns
use src.elf.fields
use src.elf.object as object_reader

const SYMBOL_SIZE = object_reader.SYMBOL_SIZE
const RELA_SIZE = object_reader.RELA_SIZE

## An object whose symbols and relocations are columnar; sections and groups stay records.
export type ColumnarObject = {
  name: Str,
  machine: request.Machine,
  sections: List[object.Section],
  symbols: columns.Symbols,
  first_global: Int,
  relocations: List[columns.Relocations],
  groups: List[object.Group],
  is_rust: Bool,
}

pure empty_relocations() -> columns.Relocations {
  columns.Relocations(offsets: [], kinds: [], symbols: [], addends: [])
}

## The symbol table as columns; same validation as the record reader.
export pure read_symbol_columns(name: Str, table: Bytes, strings: Bytes, section_count: Int, extended: Bytes?) -> Result[columns.Symbols, failure.LinkError] {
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
    let section = bytes.unpack_le(table, width: 2, offset: at + 6) ?? 0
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
    names += [object_reader.text_at(name, strings, bytes.unpack_le(table, width: 4, offset: at) ?? -1)?]
    values += [bytes.unpack_le(table, width: 8, offset: at + 8) ?? 0]
    sizes += [bytes.unpack_le(table, width: 8, offset: at + 16) ?? 0]
    flags += [info / 16 + (info % 16) * 16 + (other % 4) * 256 + (if other.word_and(128) != 0 { 1024 } else { 0 }) + tag * 2048]
    sections += [payload]
  }
  Ok(columns.Symbols(names: names, values: values, sizes: sizes, flags: flags, sections: sections))
}

## The relocation table as columns; same validation as the record reader.
export pure read_relocation_columns(name: Str, table: Bytes, symbol_count: Int, target_size: Int) -> Result[columns.Relocations, failure.LinkError] {
  if table.len() % RELA_SIZE != 0 { return Err(failure.malformed(name, "relocation table size is not a multiple of 24")) }
  var offsets: List[Int] = []
  var kinds: List[Int] = []
  var symbols: List[Int] = []
  var addends: List[Int] = []
  for index in range(table.len() / RELA_SIZE) {
    let at = index * RELA_SIZE
    let offset = bytes.unpack_le(table, width: 8, offset: at) ?? 0
    let kind = bytes.unpack_le(table, width: 4, offset: at + 8) ?? 0
    let symbol = bytes.unpack_le(table, width: 4, offset: at + 12) ?? 0
    let addend = bytes.unpack_le(table, width: 8, offset: at + 16) ?? 0
    if symbol >= symbol_count { return Err(failure.malformed(name, f"relocation {index} names symbol {symbol}")) }
    if offset < 0 or offset > target_size { return Err(failure.malformed(name, f"relocation {index} lies outside its section")) }
    offsets += [offset]
    kinds += [kind]
    symbols += [symbol]
    addends += [addend]
  }
  Ok(columns.Relocations(offsets: offsets, kinds: kinds, symbols: symbols, addends: addends))
}

pure read_group_columnar(name: Str, index: Int, sections: List[object.Section], symbols: columns.Symbols, symbol_table: Int?) -> Result[object.Group, failure.LinkError] {
  let section = sections[index]
  if section.link != symbol_table { return Err(failure.malformed(name, f"group section {index} names a missing symbol table")) }
  if section.size < 4 or section.size % 4 != 0 { return Err(failure.malformed(name, f"group section {index} has size {section.size}")) }
  if section.info >= columns.symbol_count(symbols) { return Err(failure.malformed(name, f"group section {index} names symbol {section.info}")) }
  let flags = fields.u32(name, section.data, 0)?
  if flags != 0 and flags != object_reader.GRP_COMDAT { return Err(failure.unsupported(f"{name}: section group flags {flags}")) }
  var members: List[Int] = []
  for at in range(1, section.size / 4) {
    let member = fields.u32(name, section.data, at * 4)?
    if member == 0 or member >= sections.len() or member == index { return Err(failure.malformed(name, f"group section {index} names section {member}")) }
    members += [member]
  }
  let symbol = columns.symbol_at(symbols, section.info)
  let signature = match symbol.place {
    object.InSection(target) => if symbol.kind == abi.STT_SECTION { sections[target].name } else { symbol.name }
    else => symbol.name
  }
  if signature == "" { return Err(failure.malformed(name, f"group section {index} has no signature")) }
  Ok(object.Group(signature: signature, comdat: flags == object_reader.GRP_COMDAT, members: members))
}

## Parses one object into columnar symbol and relocation tables; same validation as `object.parse`.
export pure parse_columnar(name: Str, data: Bytes, limits: request.Limits) -> Result[ColumnarObject, failure.LinkError] {
  let machine = object_reader.machine_of(name, data)?
  let table_offset = fields.u64(name, data, 40)?
  if fields.u16(name, data, 58)? != object_reader.SECTION_HEADER_SIZE { return Err(failure.malformed(name, "section header size is not 64")) }
  let numbered = object_reader.numbering(name, data, table_offset, limits)?
  let count = numbered.count
  if count > limits.sections { return Err(failure.LinkError.Limit(limit: "sections", message: f"{name}: {count} sections")) }
  if numbered.names_index >= count { return Err(failure.malformed(name, "the section name table index is out of range")) }
  let table = object_reader.slice_of(name, data, table_offset, count * object_reader.SECTION_HEADER_SIZE, "the section header table")?
  let headers = [object_reader.header_at(name, table, index * object_reader.SECTION_HEADER_SIZE)? for index in range(count)]
  if headers[0].kind != abi.SHT_NULL { return Err(failure.malformed(name, "section 0 is not the null section")) }
  let names_header = headers[numbered.names_index]
  if numbered.names_index != 0 and names_header.kind != abi.SHT_STRTAB { return Err(failure.malformed(name, "the section name table is not a string table")) }
  let section_names = object_reader.slice_of(name, data, names_header.offset, names_header.size, "the section name table")?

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
    if header.align != 0 and !object_reader.power_of_two(header.align) { return Err(failure.malformed(name, f"section {index} has alignment {header.align}")) }
    let section_name = object_reader.text_at(name, section_names, header.name)?
    if header.kind == abi.SHT_REL { return Err(failure.unsupported(f"{name}: relocations without addends")) }
    if header.kind == abi.SHT_SYMTAB and header.size / SYMBOL_SIZE > limits.symbols { return Err(failure.LinkError.Limit(limit: "symbols", message: f"{name}: too many symbols")) }
    let null_section = index == 0
    var contents = if null_section or header.kind == abi.SHT_NOBITS or header.kind == abi.SHT_NULL { b"" } else { object_reader.slice_of(name, data, header.offset, header.size, f"section {index}")? }
    var flags = header.flags
    var align = if header.align == 0 { 1 } else { header.align }
    var size = if null_section { 0 } else { header.size }
    if flags.word_and(abi.SHF_COMPRESSED) != 0 {
      let plain = object_reader.expand(name, section_name, header, contents, limits)?
      contents = plain.data
      flags = flags.word_xor(abi.SHF_COMPRESSED)
      align = plain.align
      size = plain.data.len()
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

  var symbol_table_columns: columns.Symbols = columns.Symbols(names: [], values: [], sizes: [], flags: [], sections: [])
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
    symbol_table_columns = read_symbol_columns(name, symtab.data, sections[symtab.link].data, count, extended)?
    first_global = symtab.info
    if first_global > columns.symbol_count(symbol_table_columns) { return Err(failure.malformed(name, "the first global symbol is out of range")) }
  } else if extended_table != null {
    return Err(failure.malformed(name, "extended section indices without a symbol table"))
  }

  var relocations: List[columns.Relocations] = [empty_relocations() for _ in range(count)]
  var groups: List[object.Group] = []
  for index, section in sections {
    if section.kind == abi.SHT_GROUP { groups += [read_group_columnar(name, index, sections, symbol_table_columns, symbol_table)?] }
    if section.kind == object_reader.SHT_CREL {
      if section.info >= count { return Err(failure.malformed(name, "a relocation section names a missing section")) }
      if section.link != symbol_table { return Err(failure.malformed(name, "a relocation section names a missing symbol table")) }
      let decoded = columns.columns_of_relocations(object_reader.read_crel(name, section.data, columns.symbol_count(symbol_table_columns), sections[section.info].size, limits.relocations)?)
      relocations[section.info] = if columns.relocation_count(relocations[section.info]) == 0 { decoded } else { columns.concat_relocations(relocations[section.info], decoded) }
      sections[index] = {...section, kind: abi.SHT_RELA}
      continue
    }
    if section.kind != abi.SHT_RELA { continue }
    if section.info >= count { return Err(failure.malformed(name, "a relocation section names a missing section")) }
    if section.link != symbol_table { return Err(failure.malformed(name, "a relocation section names a missing symbol table")) }
    if section.size / RELA_SIZE > limits.relocations { return Err(failure.LinkError.Limit(limit: "relocations", message: f"{name}: too many relocations")) }
    let table_columns = read_relocation_columns(name, section.data, columns.symbol_count(symbol_table_columns), sections[section.info].size)?
    relocations[section.info] = if columns.relocation_count(relocations[section.info]) == 0 { table_columns } else { columns.concat_relocations(relocations[section.info], table_columns) }
  }
  let is_rust = [section for section in sections if section.name == ".comment" and section.data.starts_with(b"rustc ")].len() > 0
  Ok(ColumnarObject(
    name: name,
    machine: machine,
    sections: sections,
    symbols: symbol_table_columns,
    first_global: first_global,
    relocations: relocations,
    groups: groups,
    is_rust: is_rust,
  ))
}
