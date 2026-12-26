##! Reads one ELF64 little-endian shared library as a link input: its soname, the libraries it needs, and the dynamic symbols
##! it defines or references, with their versions. Only .dynsym, .gnu.version, .gnu.version_d, .gnu.version_r and .dynamic
##! are read. Nothing in the file is trusted: every offset, count and index is checked.

use src.contracts.failure
use src.contracts.request
use src.elf.fields
use src.elf.gnu_note
use src.elf.names

## One dynamic symbol. version is "" for an unversioned symbol. A versioned definition is the default version (`foo@@V`,
## default_version) unless its hidden bit is set (`foo@V`, hidden). For an undefined symbol, version is the version it
## requires. align and writable describe the section that holds a defined symbol (an absolute symbol has align 1 and is
## not writable), and readonly says the symbol's address is in a PT_LOAD or PT_GNU_RELRO segment without PF_W; a copy
## relocation needs all three. Undefined symbols have align 1, are not writable and are not readonly.
export type Symbol = {
  name: Str,
  version: Str,
  version_index: Int = 0,
  default_version: Bool,
  hidden: Bool,
  value: Int,
  size: Int,
  kind: Int,
  bind: Int,
  visibility: Int,
  undefined: Bool,
  align: Int,
  writable: Bool,
  variant_pcs: Bool = false,
  readonly: Bool = false,
}

## A shared library. soname is the DT_SONAME entry, or null when there is none. needed lists DT_NEEDED in order.
## Symbols keep the .dynsym order, without the null symbol, without local symbols, and without the compatibility
## aliases the donor skips: a definition whose version is exactly the hidden unversioned one (`foo@`).
export type Library = {
  name: Str,
  soname: Str?,
  needed: List[Str],
  audit: Str = "",
  machine: request.Machine,
  symbols: List[Symbol],
  properties: List[gnu_note.Entry] = [],
}

type Header = {name: Int, kind: Int, flags: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

type Phdr = {kind: Int, flags: Int, vaddr: Int, memory_size: Int}

const HEADER_SIZE = 64
const SECTION_HEADER_SIZE = 64
const SYMBOL_SIZE = 24
const DYNAMIC_SIZE = 16
const VERDEF_SIZE = 20
const VERDAUX_SIZE = 8
const VERNEED_SIZE = 16
const VERNAUX_SIZE = 16

const ET_DYN = 3
const SHT_NULL = 0
const SHT_STRTAB = 3
const SHT_DYNAMIC = 6
const SHT_NOTE = 7
const SHT_NOBITS = 8
const SHT_DYNSYM = 11
const SHT_GNU_VERDEF = 1879048189
const SHT_GNU_VERNEED = 1879048190
const SHT_GNU_VERSYM = 1879048191
const SHF_WRITE = 1
const PF_W = 2
const PT_LOAD = 1
const PT_GNU_RELRO = 1685382482
const PROGRAM_HEADER_SIZE = 56
const SHN_UNDEF = 0
const SHN_LORESERVE = 65280
const SHN_ABS = 65521
const SHN_XINDEX = 65535
const DT_NULL = 0
const DT_NEEDED = 1
const DT_SONAME = 14
const DT_AUDIT = 1879047932
const VER_NDX_LOCAL = 0
const VER_NDX_GLOBAL = 1
const VERSYM_HIDDEN = 32768
const VERSYM_INDEX = 32767

pure slice_of(name: Str, data: Bytes, offset: Int, size: Int, what: Str) -> Result[Bytes, failure.LinkError] {
  if offset < 0 or size < 0 or offset > data.len() or size > data.len() - offset {
    return Err(failure.malformed(name, f"{what} lies outside the file"))
  }
  Ok(data.slice(offset, length: size))
}

pure text_at(name: Str, table: Bytes, offset: Int) -> Result[Str, failure.LinkError] {
  if offset == 0 { return Ok("") }
  if offset < 0 or offset >= table.len() { return Err(failure.malformed(name, "a name lies outside its string table")) }
  let end = table.find(b"\0", start: offset)
  if end == null { return Err(failure.malformed(name, "a name is not terminated")) }
  Ok(names.decode(table[offset..end]))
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
  if fields.u16(name, data, 16)? != ET_DYN { return Err(failure.unsupported(f"{name}: not a shared library")) }
  let machine = fields.u16(name, data, 18)?
  if machine == 62 { return Ok(request.Amd64) }
  if machine == 183 { return Ok(request.Arm64) }
  Err(failure.unsupported(f"{name}: machine {machine}"))
}

# When e_shnum is 0 the count is the size of section 0, and when e_shstrndx is SHN_XINDEX the string table index is its link.
# Only the count is needed here: section names are not read.
pure section_count(name: Str, data: Bytes, table_offset: Int) -> Result[Int, failure.LinkError] {
  let count = fields.u16(name, data, 60)?
  if count != 0 { return Ok(count) }
  if table_offset == 0 { return Err(failure.malformed(name, "the file has no section header table")) }
  let first = header_at(name, slice_of(name, data, table_offset, SECTION_HEADER_SIZE, "the section header table")?, 0)?
  if first.size <= 0 { return Err(failure.malformed(name, "the section count is zero")) }
  Ok(first.size)
}

# The contents of section index, which must be a real section holding bytes.
pure contents(name: Str, data: Bytes, headers: List[Header], index: Int, what: Str) -> Result[Bytes, failure.LinkError] {
  if index <= 0 or index >= headers.len() { return Err(failure.malformed(name, f"{what} names section {index}")) }
  let header = headers[index]
  if header.kind == SHT_NOBITS { return Err(failure.malformed(name, f"{what} occupies no file space")) }
  slice_of(name, data, header.offset, header.size, what)
}

# The string table a section names in its link.
pure strings_of(name: Str, data: Bytes, headers: List[Header], header: Header, what: Str) -> Result[Bytes, failure.LinkError] {
  if header.link <= 0 or header.link >= headers.len() or headers[header.link].kind != SHT_STRTAB {
    return Err(failure.malformed(name, f"{what} does not name a string table"))
  }
  contents(name, data, headers, header.link, f"the string table of {what}")
}

# The first section of a type, and null when there is none. A second one is ambiguous and refused.
pure find_kind(name: Str, headers: List[Header], kind: Int, what: Str) -> Result[Int?, failure.LinkError] {
  var found: Int? = null
  for index, header in headers {
    if header.kind != kind { continue }
    if found != null { return Err(failure.malformed(name, f"two {what} sections")) }
    found = index
  }
  Ok(found)
}

# The value of every dynamic entry with a tag, read as a string, in order. The table ends at DT_NULL or at its end.
pure dynamic_strings(name: Str, table: Bytes, strings: Bytes, tag: Int) -> Result[List[Str], failure.LinkError] {
  var found: List[Str] = []
  for index in range(table.len() / DYNAMIC_SIZE) {
    let at = index * DYNAMIC_SIZE
    let entry = fields.u64(name, table, at)?
    if entry == DT_NULL { break }
    if entry == tag { found += [text_at(name, strings, fields.u64(name, table, at + 8)?)?] }
  }
  Ok(found)
}

# Names a version index. Entries may arrive in any order and leave gaps, which stay "".
pure with_version(versions: List[Str], index: Int, text: Str) -> List[Str] {
  var next = versions
  for _ in range(index + 1 - next.len()) { next += [""] }
  next[index] = text
  next
}

# The chain of Verdef records: each names its index in vd_ndx and its own version in its first auxiliary entry.
pure definitions(name: Str, table: Bytes, strings: Bytes, versions: List[Str]) -> Result[List[Str], failure.LinkError] {
  var result = versions
  if table.is_empty() { return Ok(result) }
  var at = 0
  for _ in range(table.len() / VERDEF_SIZE + 1) {
    if at < 0 or at + VERDEF_SIZE > table.len() { return Err(failure.malformed(name, "a version definition lies outside its section")) }
    let index = fields.u16(name, table, at + 4)?
    let count = fields.u16(name, table, at + 6)?
    let aux = fields.u32(name, table, at + 12)?
    let next = fields.u32(name, table, at + 16)?
    if index == 0 or index > VERSYM_INDEX { return Err(failure.malformed(name, f"a version definition has index {index}")) }
    if count == 0 or aux < VERDEF_SIZE or at + aux + VERDAUX_SIZE > table.len() { return Err(failure.malformed(name, "a version definition has no usable name")) }
    result = with_version(result, index, text_at(name, strings, fields.u32(name, table, at + aux)?)?)
    if next == 0 { return Ok(result) }
    at += next
  }
  Err(failure.malformed(name, "the version definitions do not end"))
}

# The chain of Verneed records: each lists Vernaux entries naming the versions it requires, by vna_other.
pure requirements(name: Str, table: Bytes, strings: Bytes, versions: List[Str]) -> Result[List[Str], failure.LinkError] {
  var result = versions
  if table.is_empty() { return Ok(result) }
  var at = 0
  for _ in range(table.len() / VERNEED_SIZE + 1) {
    if at < 0 or at + VERNEED_SIZE > table.len() { return Err(failure.malformed(name, "a version requirement lies outside its section")) }
    let count = fields.u16(name, table, at + 2)?
    let aux = fields.u32(name, table, at + 8)?
    let next = fields.u32(name, table, at + 12)?
    var at_aux = at + aux
    for _ in range(count) {
      if aux < VERNEED_SIZE or at_aux + VERNAUX_SIZE > table.len() { return Err(failure.malformed(name, "a needed version lies outside its section")) }
      let index = fields.u16(name, table, at_aux + 6)?.word_and(VERSYM_INDEX)
      result = with_version(result, index, text_at(name, strings, fields.u32(name, table, at_aux + 8)?)?)
      let step = fields.u32(name, table, at_aux + 12)?
      if step == 0 { break }
      at_aux += step
    }
    if next == 0 { return Ok(result) }
    at += next
  }
  Err(failure.malformed(name, "the version requirements do not end"))
}

pure is_compatibility_alias(raw: Int, undefined: Bool) -> Bool {
  raw == VERSYM_HIDDEN + VER_NDX_GLOBAL and !undefined
}

# The program headers of a shared library, for deciding whether an address is read-only.
pure program_headers(name: Str, data: Bytes) -> Result[List[Phdr], failure.LinkError] {
  let offset = fields.u64(name, data, 32)?
  let entry_size = fields.u16(name, data, 54)?
  let count = fields.u16(name, data, 56)?
  if count == 0 { return Ok([]) }
  if entry_size != PROGRAM_HEADER_SIZE { return Err(failure.malformed(name, "program header size is not 56")) }
  let table = slice_of(name, data, offset, count * PROGRAM_HEADER_SIZE, "the program header table")?
  var found: List[Phdr] = []
  for index in range(count) {
    let at = index * PROGRAM_HEADER_SIZE
    found += [Phdr(kind: fields.u32(name, table, at)?, flags: fields.u32(name, table, at + 4)?, vaddr: fields.u64(name, table, at + 16)?, memory_size: fields.u64(name, table, at + 40)?)]
  }
  Ok(found)
}

pure in_readonly(phdrs: List[Phdr], value: Int) -> Bool {
  for header in phdrs {
    if header.kind != PT_LOAD and header.kind != PT_GNU_RELRO { continue }
    if header.flags.word_and(PF_W) != 0 { continue }
    if header.vaddr <= value and value - header.vaddr < header.memory_size { return true }
  }
  false
}

## Parses one shared library. name is only used in messages. Nothing in data is trusted.
export pure parse(name: Str, data: Bytes, limits: request.Limits) -> Result[Library, failure.LinkError] {
  let machine = machine_of(name, data)?
  let table_offset = fields.u64(name, data, 40)?
  if fields.u16(name, data, 58)? != SECTION_HEADER_SIZE { return Err(failure.malformed(name, "section header size is not 64")) }
  let count = section_count(name, data, table_offset)?
  if count > limits.sections { return Err(failure.LinkError.Limit(limit: "sections", message: f"{name}: {count} sections")) }
  let table = slice_of(name, data, table_offset, count * SECTION_HEADER_SIZE, "the section header table")?
  let headers = [header_at(name, table, index * SECTION_HEADER_SIZE)? for index in range(count)]
  if headers[0].kind != SHT_NULL { return Err(failure.malformed(name, "section 0 is not the null section")) }
  let phdrs = program_headers(name, data)?

  var properties: List[gnu_note.Entry] = []
  for index, header in headers {
    if index == 0 or header.kind != SHT_NOTE { continue }
    let note = contents(name, data, headers, index, "a note section")?
    properties += gnu_note.entries(note)
  }

  var needed: List[Str] = []
  var soname: Str? = null
  var audit = ""
  let dynamic = find_kind(name, headers, SHT_DYNAMIC, "dynamic")?
  if dynamic != null {
    let header = headers[dynamic]
    let entries = contents(name, data, headers, dynamic, "the dynamic section")?
    let strings = strings_of(name, data, headers, header, "the dynamic section")?
    needed = dynamic_strings(name, entries, strings, DT_NEEDED)?
    let names_found = dynamic_strings(name, entries, strings, DT_SONAME)?
    if !names_found.is_empty() { soname = names_found[0] }
    let audits = dynamic_strings(name, entries, strings, DT_AUDIT)?
    if !audits.is_empty() { audit = audits[0] }
  }

  let dynsym = find_kind(name, headers, SHT_DYNSYM, "dynamic symbol table")?
  if dynsym == null { return Ok(Library(name: name, soname: soname, needed: needed, audit: audit, machine: machine, symbols: [], properties: properties)) }
  let symtab = headers[dynsym]
  if symtab.size % SYMBOL_SIZE != 0 { return Err(failure.malformed(name, "dynamic symbol table size is not a multiple of 24")) }
  let total = symtab.size / SYMBOL_SIZE
  if total > limits.symbols { return Err(failure.LinkError.Limit(limit: "symbols", message: f"{name}: too many symbols")) }
  let symbol_data = contents(name, data, headers, dynsym, "the dynamic symbol table")?
  let symbol_strings = strings_of(name, data, headers, symtab, "the dynamic symbol table")?
  if symtab.info > total { return Err(failure.malformed(name, "the first global dynamic symbol is out of range")) }

  var versions: List[Str] = []
  let definitions_at = find_kind(name, headers, SHT_GNU_VERDEF, "version definition")?
  if definitions_at != null {
    versions = definitions(name, contents(name, data, headers, definitions_at, "the version definitions")?, strings_of(name, data, headers, headers[definitions_at], "the version definitions")?, versions)?
  }
  let requirements_at = find_kind(name, headers, SHT_GNU_VERNEED, "version requirement")?
  if requirements_at != null {
    versions = requirements(name, contents(name, data, headers, requirements_at, "the version requirements")?, strings_of(name, data, headers, headers[requirements_at], "the version requirements")?, versions)?
  }
  var versym: Bytes = b""
  let versym_at = find_kind(name, headers, SHT_GNU_VERSYM, "symbol version")?
  if versym_at != null {
    versym = contents(name, data, headers, versym_at, "the symbol versions")?
    if versym.len() < total * 2 { return Err(failure.malformed(name, "the symbol versions do not cover the dynamic symbols")) }
  }

  # Symbol 0 is the null symbol, and symbols below sh_info are local to the library.
  let first = if symtab.info < 1 { 1 } else { symtab.info }
  var symbols: List[Symbol] = []
  for index in range(first, total) {
    let at = index * SYMBOL_SIZE
    let shndx = bytes.unpack_le(symbol_data, width: 2, offset: at + 6) ?? SHN_UNDEF
    let undefined = shndx == SHN_UNDEF
    var align = 1
    var writable = false
    var readonly = false
    if !undefined and shndx != SHN_ABS {
      if shndx >= SHN_LORESERVE or shndx >= count { return Err(failure.malformed(name, f"dynamic symbol {index} names section {shndx}")) }
      let home = headers[shndx]
      align = if home.align == 0 { 1 } else { home.align }
      writable = home.flags.word_and(SHF_WRITE) != 0
      readonly = in_readonly(phdrs, fields.u64(name, symbol_data, at + 8)?)
    }
    let raw = if versym.is_empty() { VER_NDX_GLOBAL } else { bytes.unpack_le(versym, width: 2, offset: index * 2) ?? VER_NDX_GLOBAL }
    if is_compatibility_alias(raw, undefined) { continue }
    let number = raw.word_and(VERSYM_INDEX)
    let symbol_name = text_at(name, symbol_strings, bytes.unpack_le(symbol_data, width: 4, offset: at) ?? -1)?
    if number == VER_NDX_LOCAL and !undefined { return Err(failure.malformed(name, f"invalid version index 0 for defined symbol {symbol_name}")) }
    var version = ""
    if number > VER_NDX_GLOBAL {
      version = if number < versions.len() { versions[number] } else { "" }
      if version == "" { return Err(failure.malformed(name, f"dynamic symbol {index} has version index {number}, which names no version")) }
    }
    let hidden = version != "" and raw.word_and(VERSYM_HIDDEN) != 0
    let info = symbol_data.byte_at(at + 4) ?? 0
    symbols += [Symbol(
      name: symbol_name,
      version: version,
      version_index: if number > VER_NDX_GLOBAL { number } else { 0 },
      default_version: version != "" and !hidden and !undefined,
      hidden: hidden,
      value: bytes.unpack_le(symbol_data, width: 8, offset: at + 8) ?? 0,
      size: bytes.unpack_le(symbol_data, width: 8, offset: at + 16) ?? 0,
      kind: info % 16,
      bind: info / 16,
      visibility: (symbol_data.byte_at(at + 5) ?? 0) % 4,
      undefined: undefined,
      align: align,
      writable: writable,
      variant_pcs: (symbol_data.byte_at(at + 5) ?? 0).word_and(128) != 0,
      readonly: readonly,
    )]
  }
  Ok(Library(name: name, soname: soname, needed: needed, audit: audit, machine: machine, symbols: symbols, properties: properties))
}
