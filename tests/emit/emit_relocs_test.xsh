use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.emit.image
use src.emit.symbols as emit_symbols
use src.layout.arrange
use src.layout.merge
use src.linker.assemble
use src.linker.ehframe
use src.linker.got
use src.link
use src.reloc.tlsrelax
use src.resolve.icf
use src.resolve.symbols

const R_64 = 1
const R_PC32 = 2
const R_PLT32 = 4
const R_TLSGD = 19
const R_AARCH64_CALL26 = 283
const R_AARCH64_TLSGD_ADR_PAGE21 = 513
const R_AARCH64_TLSGD_ADD_LO12_NC = 514
const R_AARCH64_NONE = 0
const R_AARCH64_ADR_PREL_LO21 = 274
const R_AARCH64_ADR_PREL_PG_HI21 = 275
const R_AARCH64_ADD_ABS_LO12_NC = 277
const R_AARCH64_TLSLE_ADD_TPREL_HI12 = 549
const R_AARCH64_TLSLE_ADD_TPREL_LO12_NC = 551
const SHT_RELA = abi.SHT_RELA
const SHF_INFO_LINK = 64
const STT_SECTION = abi.STT_SECTION
const STT_TLS = abi.STT_TLS
const SHT_NULL = abi.SHT_NULL
const SHT_PROGBITS = abi.SHT_PROGBITS

type SectionRow = {
  index: Int,
  name: Str,
  kind: Int,
  flags: Int,
  address: Int,
  offset: Int,
  size: Int,
  link: Int,
  info: Int,
  align: Int,
  entry_size: Int,
}

type SymRow = {name: Str, info: Int, shndx: Int, value: Int, size: Int}
type RelRow = {offset: Int, kind: Int, symbol: Int, addend: Int}

pure section(name: Str, kind: Int, flags: Int, align: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  section("", SHT_NULL, 0, 1, b"")
}

pure symbol(name: Str, bind: Int, kind: Int, value: Int, size: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: value, size: size, bind: bind, kind: kind, visibility: 0, place: place)
}

pure nothing() -> object.Symbol {
  symbol("", abi.STB_LOCAL, 0, 0, 0, object.Undefined)
}

pure rel(offset: Int, kind: Int, symbol: Int, addend: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: addend)
}

pure link_fixture(units: List[object.Object], machine: request.Machine, strip: Bool, emit: Bool, discard_locals: Bool = true, icf_mode: request.Icf = request.IcfOff, output_kind: request.OutputKind = request.Static, relax_tls: Bool = false) -> Result[Bytes, failure.LinkError] {
  let wanted = request.Request(inputs: [], limits: request.Limits(), icf: icf_mode)
  let folded = icf.fold(units, wanted, symbols.resolve(units, allow_multiple: wanted.allow_multiple_definition or wanted.noinhibit_exec)?)?
  let merged = merge.merge(folded.objects)?
  let framed = ehframe.construct(merged.objects, machine, true)?
  var inputs = framed.objects
  if relax_tls {
    let found = symbols.resolve(inputs)?
    inputs = tlsrelax.relax(inputs, found.sites, {}, machine, output_kind, true, false)
  }
  let linker = assemble.join([merged.part, framed.part], machine)
  let resolved = symbols.resolve(inputs + [linker])?
  let resolution = {...resolved, slots: got.slots(inputs, machine), output_kind: output_kind}
  let layout = arrange.arrange(resolution, machine, request.Limits(), output_kind)?
  image.image(resolution, layout, machine, 0, strip, false, compression: request.DebugPlain, rules: emit_symbols.Rules(discard_locals: discard_locals), emit_relocs: emit)
}

pure u16(data: Bytes, at: Int) -> Int {
  bytes.unpack_le(data, width: 2, offset: at) ?? -1
}

pure u32(data: Bytes, at: Int) -> Int {
  bytes.unpack_le(data, width: 4, offset: at) ?? -1
}

pure u64(data: Bytes, at: Int) -> Int {
  bytes.unpack_le(data, width: 8, offset: at) ?? -1
}

pure text_at(strings: Bytes, offset: Int) -> Str {
  let end = strings.find(b"\0", start: offset) ?? offset
  strings.slice(offset, length: end - offset).utf8() ?? "?"
}

pure sections_of(image: Bytes) -> List[SectionRow] {
  let table = u64(image, 40)
  let count = u16(image, 60)
  let names_header = table + u16(image, 62) * 64
  let names = image.slice(u64(image, names_header + 24), length: u64(image, names_header + 32))
  var rows: List[SectionRow] = []
  for index in range(count) {
    let at = table + index * 64
    rows += [SectionRow(
      index: index,
      name: text_at(names, u32(image, at)),
      kind: u32(image, at + 4),
      flags: u64(image, at + 8),
      address: u64(image, at + 16),
      offset: u64(image, at + 24),
      size: u64(image, at + 32),
      link: u32(image, at + 40),
      info: u32(image, at + 44),
      align: u64(image, at + 48),
      entry_size: u64(image, at + 56),
    )]
  }
  rows
}

pure section_index(rows: List[SectionRow], name: Str) -> Int {
  for row in rows {
    if row.name == name { return row.index }
  }
  -1
}

pure symbols_of(image: Bytes, rows: List[SectionRow]) -> List[SymRow] {
  let at = section_index(rows, ".symtab")
  if at < 0 { return [] }
  let table = rows[at]
  let strings = image.slice(rows[table.link].offset, length: rows[table.link].size)
  let data = image.slice(table.offset, length: table.size)
  var found: List[SymRow] = []
  for index in range(data.len() / 24) {
    let entry = index * 24
    found += [SymRow(
      name: text_at(strings, u32(data, entry)),
      info: data.byte_at(entry + 4) ?? 0,
      shndx: u16(data, entry + 6),
      value: u64(data, entry + 8),
      size: u64(data, entry + 16),
    )]
  }
  found
}

pure symbol_index(symbols: List[SymRow], name: Str) -> Int {
  for index, item in symbols {
    if item.name == name { return index }
  }
  -1
}

pure relocs_of(image: Bytes, section: SectionRow) -> List[RelRow] {
  let data = image.slice(section.offset, length: section.size)
  var found: List[RelRow] = []
  for index in range(section.size / 24) {
    let entry = index * 24
    found += [RelRow(offset: u64(data, entry), kind: u32(data, entry + 8), symbol: u32(data, entry + 12), addend: u64(data, entry + 16))]
  }
  found
}

pure shifted(index: Int) -> object.Place {
  object.InSection(index)
}

# Sections 1 .text, 2 .data, 3 discarded .text.dead, 4 .debug_info. Relocations name the section symbols, a named local,
# a defining global, and a symbol of the discarded section.
pure basic_unit() -> object.Object {
  object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(20)?),
      section(".data", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 8, bytes.zero(16)?),
      section(".text.dead", SHT_NULL, 0, 1, b""),
      section(".debug_info", SHT_PROGBITS, 0, 1, bytes.zero(8)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("helper", abi.STB_LOCAL, 0, 4, 4, shifted(1)),
      symbol("dead", abi.STB_LOCAL, 0, 0, 0, shifted(3)),
      symbol("main", abi.STB_GLOBAL, 0, 0, 8, shifted(1)),
      symbol("value", abi.STB_GLOBAL, 0, 0, 4, shifted(2)),
    ]), 
    first_global: 5, 
    relocations: object.columns_of_relocation_sections([
      [],
      [rel(0, R_PC32, 1, -4), rel(4, R_PLT32, 3, -4), rel(8, R_PC32, 5, -4)],
      [rel(0, R_64, 2, 8), rel(8, R_64, 6, 0)],
      [],
      [rel(0, R_64, 4, 0)],
    ]), 
  )
}

test keeps_relocations_with_output_addresses_indices_and_addends {
  let image = link_fixture([basic_unit()], request.Amd64, false, true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let text = rows[section_index(rows, ".text")]
  let data = rows[section_index(rows, ".data")]
  let rela_text_at = section_index(rows, ".rela.text")
  let rela_data_at = section_index(rows, ".rela.data")
  let symtab = rows[section_index(rows, ".symtab")]
  assert rela_text_at > 0
  assert rela_data_at > 0
  let rela_text = rows[rela_text_at]
  let rela_data = rows[rela_data_at]
  assert rela_text.kind == SHT_RELA
  assert rela_text.flags == SHF_INFO_LINK
  assert rela_text.align == 8
  assert rela_text.entry_size == 24
  assert rela_text.address == 0
  assert rela_text.link == symtab.index
  assert rela_text.info == text.index
  assert rela_text.size == 3 * 24
  assert rela_data.info == data.index
  assert rela_data.size == 2 * 24
  # Every section has a symbol at its own index; the section symbols come before the input locals and globals.
  assert symbols.len() == 1 + (rows.len() - 1) + 1 + 2
  for index in range(1, rows.len()) {
    assert symbols[index].info % 16 == STT_SECTION
    assert symbols[index].shndx == index
  }
  assert symtab.info == symbol_index(symbols, "main")
  assert symbols[symbol_index(symbols, "helper")].value == text.address + 4
  assert symbols[symbol_index(symbols, "main")].value == text.address
  assert symbols[symbol_index(symbols, "value")].value == data.address
  let text_relocs = relocs_of(image, rela_text)
  assert text_relocs[0].offset == text.address
  assert text_relocs[0].kind == R_PC32
  assert text_relocs[0].symbol == text.index
  assert text_relocs[0].addend == -4
  assert text_relocs[1].offset == text.address + 4
  assert text_relocs[1].kind == R_PLT32
  assert text_relocs[1].symbol == symbol_index(symbols, "helper")
  assert text_relocs[1].addend == -4
  assert text_relocs[2].offset == text.address + 8
  assert text_relocs[2].kind == R_PC32
  assert text_relocs[2].symbol == symbol_index(symbols, "main")
  assert text_relocs[2].addend == -4
  let data_relocs = relocs_of(image, rela_data)
  assert data_relocs[0].offset == data.address
  assert data_relocs[0].kind == R_64
  assert data_relocs[0].symbol == data.index
  assert data_relocs[0].addend == 8
  assert data_relocs[1].offset == data.address + 8
  assert data_relocs[1].symbol == symbol_index(symbols, "value")
  assert data_relocs[1].addend == 0
}

test a_relocation_against_a_discarded_section_keeps_nothing {
  let image = link_fixture([basic_unit()], request.Amd64, false, true)?
  let rows = sections_of(image)
  let at = section_index(rows, ".rela.debug_info")
  assert at > 0
  let relocs = relocs_of(image, rows[at])
  assert relocs.len() == 1
  assert relocs[0].kind == R_64
  assert relocs[0].symbol == 0
  assert relocs[0].addend == 0
  assert section_index(rows, ".rela.text.dead") < 0
}

test without_emit_relocs_the_output_is_unchanged {
  let image = link_fixture([basic_unit()], request.Amd64, false, false)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  assert section_index(rows, ".rela.text") < 0
  assert symbols.len() == 1 + (rows.len() - 1) + 1 + 2
  for index in range(1, rows.len()) {
    assert symbols[index].info % 16 == STT_SECTION
    assert symbols[index].shndx == index
  }
  assert symbols[symbol_index(symbols, "helper")].info / 16 == abi.STB_LOCAL
  assert symbols[symbol_index(symbols, "main")].name == "main"
  assert symbols[symbol_index(symbols, "value")].name == "value"
}

test emits_nothing_for_an_output_section_without_relocations {
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(4)?)], 
    symbols: object.columns_of_symbols([nothing(), symbol("main", abi.STB_GLOBAL, 0, 0, 4, shifted(1))]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let image = link_fixture([object], request.Amd64, false, true)?
  let rows = sections_of(image)
  assert section_index(rows, ".rela.text") < 0
  assert section_index(rows, ".symtab") > 0
  assert symbols_of(image, rows)[1].info % 16 == STT_SECTION
}

test a_merged_string_reference_becomes_the_merged_section_and_entry_offset {
  let strings = section(".rodata.str1.1", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_MERGE + abi.SHF_STRINGS, 1, b"hi\0bye\0")
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(8)?),
      strings,
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("main", abi.STB_GLOBAL, 0, 0, 8, shifted(1)),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_PC32, 2, -1)], []]), 
  )
  let image = link_fixture([object], request.Amd64, false, true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let rodata_at = section_index(rows, ".rodata")
  assert rodata_at > 0
  let rodata = rows[rodata_at]
  assert image.slice(rodata.offset, length: rodata.size) == b"hi\0bye\0"
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 1
  assert relocs[0].kind == R_PC32
  assert relocs[0].symbol == rodata.index
  assert relocs[0].addend == -1
  assert symbols[rodata.index].info % 16 == STT_SECTION
}

# A CIE as compilers write it for x86-64: version 1, "zR", pointers pc-relative 4-byte.
const CIE = b"\x14\0\0\0\0\0\0\0\x01zR\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"

pure le(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b""
  }
}

pure fde(distance: Int, range: Int) -> Bytes {
  bytes.concat([b"\x10\0\0\0", le(distance), b"\0\0\0\0", le(range), b"\0\x41\x0e\x10"])
}

test eh_frame_relocations_are_merged_and_rebased {
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(16)?),
      section(".eh_frame", SHT_PROGBITS, abi.SHF_ALLOC, 8, bytes.concat([CIE, fde(28, 16)])),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("main", abi.STB_GLOBAL, 0, 0, 16, shifted(1)),
    ]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [], [rel(32, R_PC32, 1, 0)]]), 
  )
  let image = link_fixture([object], request.Amd64, false, true)?
  let rows = sections_of(image)
  let frame = rows[section_index(rows, ".eh_frame")]
  let at = section_index(rows, ".rela.eh_frame")
  assert at > 0
  let rela = rows[at]
  assert rela.info == frame.index
  assert rela.link == section_index(rows, ".symtab")
  assert rela.flags == SHF_INFO_LINK
  let relocs = relocs_of(image, rela)
  assert relocs.len() == 1
  assert relocs[0].offset == frame.address + 32
  assert relocs[0].kind == R_PC32
  assert relocs[0].symbol == section_index(rows, ".text")
  assert relocs[0].addend == 0
}

test an_amd64_tls_sequence_keeps_the_marker_relocations {
  let code = bytes.from_ints([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0]) ?? b""
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, code),
      section(".tdata", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, 4, bytes.zero(4)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("gd", abi.STB_LOCAL, STT_TLS, 0, 4, shifted(2)),
      symbol("__tls_get_addr", abi.STB_GLOBAL, 0, 0, 0, object.Undefined),
    ]), 
    first_global: 4, 
    relocations: object.columns_of_relocation_sections([[], [rel(4, R_TLSGD, 3, -4), rel(12, R_PLT32, 4, -4)], []]), 
  )
  let image = link_fixture([object], request.Amd64, false, true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let text = rows[section_index(rows, ".text")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 2
  assert relocs[0].offset == text.address + 4
  assert relocs[0].kind == R_TLSGD
  assert relocs[0].symbol == symbol_index(symbols, "gd")
  assert relocs[0].addend == -4
  let rewritten = image.slice(text.offset, length: 12)
  assert rewritten == (bytes.from_ints([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192]) ?? b"")
}

test an_executable_tls_sequence_keeps_the_marker_and_is_relaxed {
  let code = bytes.from_ints([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0]) ?? b""
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, code),
      section(".tdata", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, 4, bytes.zero(4)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("gd", abi.STB_LOCAL, STT_TLS, 0, 4, shifted(2)),
      symbol("__tls_get_addr", abi.STB_GLOBAL, 0, 0, 0, object.Undefined),
    ]), 
    first_global: 4, 
    relocations: object.columns_of_relocation_sections([[], [rel(4, R_TLSGD, 3, -4), rel(12, R_PLT32, 4, -4)], []]), 
  )
  let image = link_fixture([object], request.Amd64, false, true, output_kind: request.Exec)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let text = rows[section_index(rows, ".text")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 2
  assert relocs[0].offset == text.address + 4
  assert relocs[0].kind == R_TLSGD
  assert relocs[0].symbol == symbol_index(symbols, "gd")
  assert relocs[0].addend == -4
  assert relocs[1].offset == text.address + 12
  assert relocs[1].kind == R_PLT32
  assert relocs[1].symbol == symbol_index(symbols, "__tls_get_addr")
  assert relocs[1].addend == -4
  let rewritten = image.slice(text.offset, length: 12)
  assert rewritten == (bytes.from_ints([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192]) ?? b"")
}

test an_executable_tls_sequence_relaxed_before_layout_keeps_the_marker_relocations {
  let code = bytes.from_ints([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0]) ?? b""
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, code),
      section(".tdata", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, 4, bytes.zero(4)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("gd", abi.STB_LOCAL, STT_TLS, 0, 4, shifted(2)),
      symbol("__tls_get_addr", abi.STB_GLOBAL, 0, 0, 0, object.Undefined),
    ]), 
    first_global: 4, 
    relocations: object.columns_of_relocation_sections([[], [rel(4, R_TLSGD, 3, -4), rel(12, R_PLT32, 4, -4)], []]), 
  )
  let image = link_fixture([object], request.Amd64, false, true, output_kind: request.Exec, relax_tls: true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let text = rows[section_index(rows, ".text")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 2
  assert relocs[0].offset == text.address + 4
  assert relocs[0].kind == R_TLSGD
  assert relocs[0].symbol == symbol_index(symbols, "gd")
  assert relocs[0].addend == -4
  assert relocs[1].offset == text.address + 12
  assert relocs[1].kind == R_PLT32
  assert relocs[1].symbol == symbol_index(symbols, "__tls_get_addr")
  assert relocs[1].addend == -4
  let rewritten = image.slice(text.offset, length: 12)
  assert rewritten == (bytes.from_ints([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192]) ?? b"")
}

test an_aarch64_tls_sequence_rewrites_the_relocation_types {
  let code = bytes.concat([
    (bytes.pack_le(2415919104, 4) ?? b""),
    (bytes.pack_le(2432696320, 4) ?? b""),
    (bytes.pack_le(2483027968, 4) ?? b""),
  ])
  let object = object.Object(
    name: "a.o", 
    machine: request.Arm64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, code),
      section(".tdata", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, 4, bytes.zero(4)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("gd", abi.STB_LOCAL, STT_TLS, 0, 4, shifted(2)),
    ]), 
    first_global: 4, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_AARCH64_TLSGD_ADR_PAGE21, 3, 0), rel(4, R_AARCH64_TLSGD_ADD_LO12_NC, 3, 0), rel(8, R_AARCH64_CALL26, 3, 0)], []]), 
  )
  let image = link_fixture([object], request.Arm64, false, true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let text = rows[section_index(rows, ".text")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 3
  assert relocs[0].offset == text.address
  assert relocs[0].kind == R_AARCH64_NONE
  assert relocs[1].offset == text.address + 4
  assert relocs[1].kind == R_AARCH64_TLSLE_ADD_TPREL_HI12
  assert relocs[2].offset == text.address + 8
  assert relocs[2].kind == R_AARCH64_TLSLE_ADD_TPREL_LO12_NC
  for item in relocs {
    assert item.symbol == symbol_index(symbols, "gd")
    assert item.addend == 0
  }
}

pure adr_word(register: Int, distance: Int) -> Int {
  (268435456 + register).word_or(distance.word_and(3).word_shl(29)).word_or(distance.word_sar(2).word_and(524287).word_shl(5))
}

test an_aarch64_address_pair_relaxes_to_nop_and_adr {
  let code = bytes.concat([le(2415919104 + 8), le(2432696320 + 256 + 8)])
  let object = object.Object(
    name: "a.o", 
    machine: request.Arm64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, code),
      section(".data", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 4, bytes.zero(4)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_AARCH64_ADR_PREL_PG_HI21, 2, 0), rel(4, R_AARCH64_ADD_ABS_LO12_NC, 2, 0)], []]), 
  )
  let image = link_fixture([object], request.Arm64, false, true)?
  let rows = sections_of(image)
  let text = rows[section_index(rows, ".text")]
  let data = rows[section_index(rows, ".data")]
  let distance = data.address - (text.address + 4)
  let rewritten = bytes.concat([le(3573751839), le(adr_word(8, distance))])
  assert image.slice(text.offset, length: 8) == rewritten
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 2
  assert relocs[0].offset == text.address
  assert relocs[0].kind == R_AARCH64_NONE
  assert relocs[0].symbol == data.index
  assert relocs[0].addend == 0
  assert relocs[1].offset == text.address + 4
  assert relocs[1].kind == R_AARCH64_ADR_PREL_LO21
  assert relocs[1].symbol == data.index
  assert relocs[1].addend == 0
}

test strip_all_with_emit_relocs_is_refused {
  match link_fixture([basic_unit()], request.Amd64, true, true) {
    Ok(_) => assert false
    Err(failure.LinkError.Unsupported {message, ..}) => assert "--strip-all may not be used with --emit-relocs" in message
    Err(_) => assert false
  }
}

test the_request_with_emit_relocs_is_accepted {
  let wanted = request.Request(inputs: [], limits: request.Limits(), emit_relocs: true)
  match link.refuse_unimplemented(wanted) {
    Ok(_) => assert 1 == 1
    Err(_) => assert false
  }
}

test emit_relocs_keeps_local_dot_l_symbols_unless_discard_locals {
  let object = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(8)?)], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol(".Ltmp", abi.STB_LOCAL, 0, 0, 0, shifted(1)),
      symbol("main", abi.STB_GLOBAL, 0, 0, 8, shifted(1)),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_PC32, 2, -4)]]), 
  )
  let kept = link_fixture([object], request.Amd64, false, true, discard_locals: false)?
  let kept_rows = sections_of(kept)
  let kept_symbols = symbols_of(kept, kept_rows)
  let kept_relocs = relocs_of(kept, kept_rows[section_index(kept_rows, ".rela.text")])
  assert symbol_index(kept_symbols, ".Ltmp") > 0
  assert kept_relocs[0].symbol == symbol_index(kept_symbols, ".Ltmp")
  assert kept_relocs[0].addend == -4
  let dropped = link_fixture([object], request.Amd64, false, true)?
  let dropped_rows = sections_of(dropped)
  let dropped_symbols = symbols_of(dropped, dropped_rows)
  let dropped_relocs = relocs_of(dropped, dropped_rows[section_index(dropped_rows, ".rela.text")])
  assert symbol_index(dropped_symbols, ".Ltmp") < 0
  assert dropped_relocs[0].symbol == 0
  assert dropped_relocs[0].addend == 0
}

test a_global_reference_uses_its_definition_s_symbol_index {
  let caller = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [null_section(), section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(8)?)], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("main", abi.STB_GLOBAL, 0, 0, 8, shifted(1)),
      symbol("shared", abi.STB_GLOBAL, 0, 0, 0, object.Undefined),
    ]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_PC32, 3, -4)]]), 
  )
  let holder = object.Object(
    name: "b.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, bytes.zero(4)?),
      section(".data", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 8, bytes.zero(8)?),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("shared", abi.STB_GLOBAL, 0, 4, 4, shifted(2)),
    ]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let image = link_fixture([caller, holder], request.Amd64, false, true)?
  let rows = sections_of(image)
  let symbols = symbols_of(image, rows)
  let data = rows[section_index(rows, ".data")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 1
  assert relocs[0].symbol == symbol_index(symbols, "shared")
  assert symbols[relocs[0].symbol].value == data.address + 4
  assert relocs[0].addend == -4
}

test folded_section_symbols_refer_to_the_leader {
  let first = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text.f1", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, bytes.from_ints([1, 2, 3, 4]) ?? b""),
      section(".gcc_except_table.f1", SHT_PROGBITS, abi.SHF_ALLOC, 4, b"\x07\x08\x09\x0a"),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("f1", abi.STB_GLOBAL, 0, 0, 4, shifted(1)),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_PC32, 2, -4)], []]), 
  )
  let second = object.Object(
    name: "b.o", 
    machine: request.Amd64, 
    sections: [
      null_section(),
      section(".text.f2", SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, bytes.from_ints([5, 6, 7, 8]) ?? b""),
      section(".gcc_except_table.f2", SHT_PROGBITS, abi.SHF_ALLOC, 4, b"\x07\x08\x09\x0a"),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(1)),
      symbol("", abi.STB_LOCAL, STT_SECTION, 0, 0, shifted(2)),
      symbol("f2", abi.STB_GLOBAL, 0, 0, 4, shifted(1)),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [rel(0, R_PC32, 2, -4)], []]), 
  )
  let image = link_fixture([first, second], request.Amd64, false, true, icf_mode: request.IcfAll)?
  let rows = sections_of(image)
  let table = rows[section_index(rows, ".gcc_except_table")]
  let relocs = relocs_of(image, rows[section_index(rows, ".rela.text")])
  assert relocs.len() == 2
  assert relocs[0].symbol == table.index
  assert relocs[1].symbol == table.index
  assert relocs[0].addend == -4
  assert relocs[1].addend == -4
}

test a_relocatable_output_with_strip_all_is_accepted {
  let wanted = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Relocatable, strip: request.StripDebug)
  match link.refuse_unimplemented(wanted) {
    Ok(_) => assert 1 == 1
    Err(_) => assert false
  }
}
