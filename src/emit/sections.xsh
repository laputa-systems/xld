##! The section header table and the tables that follow the segments: .symtab, .strtab and .shstrtab.

use src.contracts.abi
use src.contracts.failure
use src.contracts.plan
use src.emit.pack
use src.emit.strtab

const HEADER_SIZE = 64
const SYMBOL_SIZE = 24
# Section indices from SHN_LORESERVE up are reserved, and the count must stay below them.
const MOST_SECTIONS = 65279

## The symbol table and its strings, ready to write. first_global is the index of the first non-local symbol.
export type Tables = {symtab: Bytes, strtab: Bytes, first_global: Int}

## What follows the segments: the bytes from the end of the file contents, where the header table starts, its counts,
## and the size of a section header entry (0 when the image has no section header table).
export type Tail = {data: Bytes, table_offset: Int, count: Int, names_index: Int, header_size: Int = 64}

type Header = {name: Int, kind: Int, flags: Int, address: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

## The section header index of every input section that is in the output, and 0 for the others.
export pure indices(resolution: plan.Resolution, layout: plan.Layout) -> List[List[Int]] {
  var found = [[0 for _ in unit.sections] for unit in resolution.objects]
  for position, chunk in layout.chunks {
    for piece in chunk.pieces { found[piece.object][piece.section] = position + 1 }
  }
  found
}

pure encode(header: Header) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(header.name, 4)?, pack.field(header.kind, 4)?, pack.field(header.flags, 8)?, pack.field(header.address, 8)?,
    pack.field(header.offset, 8)?, pack.field(header.size, 8)?, pack.field(header.link, 4)?, pack.field(header.info, 4)?,
    pack.field(header.align, 8)?, pack.field(header.entry_size, 8)?,
  ]))
}

pure aligned(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

# The section header index of the output section named name, or 0 when there is none.
pure index_of(layout: plan.Layout, name: Str) -> Int {
  for position, chunk in layout.chunks {
    if chunk.name == name { return position + 1 }
  }
  0
}

const SHF_INFO_LINK = 64
const STT_FUNC_DYNAMIC_INFO = 1

## Builds the tables and the section header table for a file whose contents end at content_end. A null symbols leaves
## .symtab and .strtab out. Header order: null, one per chunk in layout order, then .symtab, .strtab, .shstrtab, and
## .gdb_index last. Its contents follow the section header table, as the donor places them. Without section headers the
## tables follow the contents in the donor's order, .strtab then .symtab, and there is no .shstrtab or header table.
export pure tail(layout: plan.Layout, symbols: Tables?, content_end: Int, headers: Bool = true, gdb_index: Bytes? = null) -> Result[Tail, failure.LinkError] {
  if !headers {
    if symbols != null {
      let strtab_start = content_end
      let symtab_start = aligned(strtab_start + symbols.strtab.len(), 8)
      let pad = symtab_start - strtab_start - symbols.strtab.len()
      return Ok(Tail(data: bytes.concat([symbols.strtab, pack.padding(pad)?, symbols.symtab]), table_offset: 0, count: 0, names_index: 0, header_size: 0))
    }
    return Ok(Tail(data: b"", table_offset: 0, count: 0, names_index: 0, header_size: 0))
  }
  let count = 1 + layout.chunks.len() + (if symbols == null { 1 } else { 3 }) + (if gdb_index == null { 0 } else { 1 })
  if count > MOST_SECTIONS { return Err(failure.unsupported(f"{count} output sections, more than {MOST_SECTIONS}")) }
  var names = [chunk.name for chunk in layout.chunks]
  if symbols != null { names += [".symtab", ".strtab"] }
  names += [".shstrtab"]
  if gdb_index != null { names += [".gdb_index"] }
  let strings = strtab.build(names)
  var headers = [Header(name: 0, kind: abi.SHT_NULL, flags: 0, address: 0, offset: 0, size: 0, link: 0, info: 0, align: 0, entry_size: 0)]
  for chunk in layout.chunks {
    var link = chunk.link
    var info = chunk.info
    var flags = chunk.flags
    if chunk.name == ".dynsym" {
      link = index_of(layout, ".dynstr")
      info = STT_FUNC_DYNAMIC_INFO
    } else if chunk.name == ".gnu.version" {
      link = index_of(layout, ".dynsym")
    } else if chunk.name == ".gnu.version_r" or chunk.name == ".gnu.version_d" {
      link = index_of(layout, ".dynstr")
    } else if chunk.name == ".hash" or chunk.name == ".gnu.hash" or chunk.name == ".rela.dyn" {
      link = index_of(layout, ".dynsym")
    } else if chunk.name == ".rela.plt" {
      link = index_of(layout, ".dynsym")
      info = index_of(layout, ".got.plt")
      flags = flags.word_or(SHF_INFO_LINK)
    } else if chunk.name == ".dynamic" {
      link = index_of(layout, ".dynstr")
    }
    headers += [Header(name: strtab.offset(strings, chunk.name), kind: chunk.kind, flags: flags, address: chunk.address, offset: chunk.offset, size: chunk.size, link: link, info: info, align: chunk.align, entry_size: chunk.entry_size)]
  }
  var parts: List[Bytes] = []
  var cursor = content_end
  if symbols != null {
    let symtab_start = aligned(cursor, 8)
    let strtab_start = symtab_start + symbols.symtab.len()
    parts += [pack.padding(symtab_start - cursor)?, symbols.symtab, symbols.strtab]
    let symtab_index = headers.len()
    headers += [Header(name: strtab.offset(strings, ".symtab"), kind: abi.SHT_SYMTAB, flags: 0, address: 0, offset: symtab_start, size: symbols.symtab.len(), link: symtab_index + 1, info: symbols.first_global, align: 8, entry_size: SYMBOL_SIZE)]
    headers += [Header(name: strtab.offset(strings, ".strtab"), kind: abi.SHT_STRTAB, flags: 0, address: 0, offset: strtab_start, size: symbols.strtab.len(), link: 0, info: 0, align: 1, entry_size: 0)]
    cursor = strtab_start + symbols.strtab.len()
  }
  let names_index = headers.len()
  headers += [Header(name: strtab.offset(strings, ".shstrtab"), kind: abi.SHT_STRTAB, flags: 0, address: 0, offset: cursor, size: strings.data.len(), link: 0, info: 0, align: 1, entry_size: 0)]
  parts += [strings.data]
  cursor += strings.data.len()
  let table_offset = aligned(cursor, 8)
  let table_end = table_offset + (headers.len() + (if gdb_index == null { 0 } else { 1 })) * HEADER_SIZE
  var index_at = table_end
  if gdb_index != null {
    let payload = gdb_index ?? b""
    index_at = aligned(table_end, 4)
    headers += [Header(name: strtab.offset(strings, ".gdb_index"), kind: abi.SHT_PROGBITS, flags: 0, address: 0, offset: index_at, size: payload.len(), link: 0, info: 0, align: 4, entry_size: 0)]
  }
  parts += [pack.padding(table_offset - cursor)?]
  for header in headers { parts += [encode(header)?] }
  if gdb_index != null {
    let payload = gdb_index ?? b""
    parts += [pack.padding(index_at - table_end)?, payload]
  }
  Ok(Tail(data: bytes.concat(parts), table_offset: table_offset, count: headers.len(), names_index: names_index))
}
