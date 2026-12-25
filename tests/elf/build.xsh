##! Builds small ELF64 relocatable objects, byte by byte, for tests of the reader and the passes after it.
##! A Spec lists the sections after the null section; file adds .shstrtab as the last one and lays everything out.

use src.contracts.abi

## One section to write. The data of a NOBITS section is not written; size, when set, overrides the data's length.
export type Section = {name: Bytes, kind: Int, flags: Int = 0, align: Int = 1, entry_size: Int = 0, link: Int = 0, info: Int = 0, data: Bytes = b"", size: Int? = null}

## An object to write. extended writes e_shnum 0 and e_shstrndx 0xffff with the real values in section 0.
export type Spec = {machine: Int = 62, sections: List[Section], extended: Bool = false}

## An object's bytes and the offsets of its headers and tables, where a flipped byte changes how the file is read.
export type Built = {data: Bytes, hot: List[Int]}

## Strings written as a string table: data starts with a NUL, and offsets[i] is where names[i] starts.
export type Strings = {data: Bytes, offsets: List[Int]}

const HEADER_SIZE = 64
const SECTION_HEADER_SIZE = 64

## An unsigned or two's complement little-endian field of 1, 2, 4 or 8 bytes.
export pure le(value: Int, width: Int) -> Bytes {
  if value < 0 { bytes.pack_signed(value, width: width, endian: "little")? } else { bytes.pack_le(value, width: width)? }
}

## The bytes of a list of 32-bit words, as in group sections and SHT_SYMTAB_SHNDX.
export pure words(values: List[Int]) -> Bytes {
  bytes.concat([le(value, 4) for value in values])
}

## A symbol table entry.
export pure symbol(name: Int, info: Int, shndx: Int, value: Int, size: Int) -> Bytes {
  bytes.concat([le(name, 4), le(info, 1), le(0, 1), le(shndx, 2), le(value, 8), le(size, 8)])
}

## A relocation table entry.
export pure rela(offset: Int, symbol: Int, kind: Int, addend: Int) -> Bytes {
  bytes.concat([le(offset, 8), le(kind, 4), le(symbol, 4), le(addend, 8)])
}

## A string table holding the names.
export pure strings(names: List[Bytes]) -> Strings {
  var parts: List[Bytes] = [b"\0"]
  var offsets: List[Int] = []
  var at = 1
  for name in names {
    offsets += [at]
    parts += [name, b"\0"]
    at += name.len() + 1
  }
  Strings(data: bytes.concat(parts), offsets: offsets)
}

pure padding(at: Int) -> Int {
  (8 - at % 8) % 8
}

pure section_header(name: Int, section: Section, offset: Int, size: Int) -> Bytes {
  bytes.concat([
    le(name, 4), le(section.kind, 4), le(section.flags, 8), le(0, 8), le(offset, 8), le(size, 8),
    le(section.link, 4), le(section.info, 4), le(section.align, 8), le(section.entry_size, 8),
  ])
}

## Lays out the file: header, section contents in order, then the section header table.
export pure file(spec: Spec) -> Built {
  let names = strings([section.name for section in spec.sections] + [b".shstrtab"])
  let shstrtab = Section(name: b".shstrtab", kind: abi.SHT_STRTAB, data: names.data)
  let all = spec.sections + [shstrtab]
  let count = all.len() + 1
  let null_section = Section(name: b"", kind: abi.SHT_NULL, size: if spec.extended { count } else { 0 }, link: if spec.extended { count - 1 } else { 0 })

  var parts: List[Bytes] = []
  var hot: List[Int] = [at for at in range(HEADER_SIZE)]
  var headers: List[Bytes] = [section_header(0, null_section, 0, if spec.extended { count } else { 0 })]
  var at = HEADER_SIZE
  for index, section in all {
    let gap = padding(at)
    parts += [bytes.zero(gap)?]
    at += gap
    let size = section.size ?? section.data.len()
    headers += [section_header(names.offsets[index], section, at, size)]
    if section.kind != abi.SHT_NOBITS {
      parts += [section.data]
      if section.kind != abi.SHT_PROGBITS { hot += [offset for offset in range(at, at + section.data.len())] }
      at += section.data.len()
    }
  }
  let gap = padding(at)
  parts += [bytes.zero(gap)?]
  at += gap
  let table = at
  hot += [offset for offset in range(table, table + count * SECTION_HEADER_SIZE)]
  let shnum = if spec.extended or count >= abi.SHN_LORESERVE { 0 } else { count }
  let shstrndx = if spec.extended { abi.SHN_XINDEX } else { count - 1 }
  let header = bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    le(1, 2), le(spec.machine, 2), le(1, 4), le(0, 8), le(0, 8), le(table, 8), le(0, 4),
    le(HEADER_SIZE, 2), le(0, 2), le(0, 2), le(SECTION_HEADER_SIZE, 2), le(shnum, 2), le(shstrndx, 2),
  ])
  Built(data: bytes.concat([header] + parts + headers), hot: hot)
}

## A valid object with .text, .rela.text, .data, a COMDAT group of the first two named by `main`, .symtab and .strtab.
## Symbols: 1 is the section symbol of .data, 2 is `main` in .text, 3 is the undefined `puts`. Sections: 1 .text, 2 .rela.text,
## 3 .data, 4 .group, 5 .symtab, 6 .strtab, and with extended also 7 .symtab_shndx, which gives symbol 1 its section.
export pure sample_spec(extended: Bool) -> Spec {
  let symbol_names = strings([b"main", b"puts"])
  let symbol_table = bytes.concat([
    symbol(0, 0, 0, 0, 0),
    symbol(0, 3, if extended { abi.SHN_XINDEX } else { 3 }, 0, 0),
    symbol(symbol_names.offsets[0], 18, 1, 0, 16),
    symbol(symbol_names.offsets[1], 16, 0, 0, 0),
  ])
  let base = [
    Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 16, data: b"\x90".repeat(16)?),
    Section(name: b".rela.text", kind: abi.SHT_RELA, flags: 64, align: 8, entry_size: 24, link: 5, info: 1, data: rela(4, 3, 4, -4)),
    Section(name: b".data", kind: abi.SHT_PROGBITS, flags: 3, align: 8, data: b"\x01\x02\x03\x04\x05\x06\x07\x08"),
    Section(name: b".group", kind: abi.SHT_GROUP, align: 4, entry_size: 4, link: 5, info: 2, data: words([1, 1, 2])),
    Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 6, info: 2, data: symbol_table),
    Section(name: b".strtab", kind: abi.SHT_STRTAB, data: symbol_names.data),
  ]
  let more = [Section(name: b".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, align: 4, entry_size: 4, link: 5, data: words([0, 3, 0, 0]))]
  Spec(sections: if extended { base + more } else { base }, extended: extended)
}
