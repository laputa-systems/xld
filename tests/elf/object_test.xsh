use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.elf.names
use src.elf.object as reader
use src.codec.zstd_writer
use tests.elf.build

pure limits() -> request.Limits {
  request.Limits()
}

pure parse(built: build.Built) -> Result[object.Object, failure.LinkError] {
  reader.parse("t.o", built.data, limits())
}

pure replaced(spec: build.Spec, index: Int, section: build.Section) -> build.Spec {
  {...spec, sections: [if at == index { section } else { spec.sections[at] } for at in range(spec.sections.len())]}
}

# The text of the failure, or "" when the object was accepted.
pure refusal(built: build.Built) -> Str {
  match parse(built) {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message, ..}) => message
    Err(failure.LinkError.Unsupported {message, ..}) => message
    Err(failure.LinkError.Limit {message, ..}) => message
    Err(_) => "other failure"
  }
}

pure refuses(built: build.Built, part: Str) -> Bool {
  part in refusal(built)
}

test reads_the_sample_object {
  let unit = parse(build.file(build.sample_spec(false)))?
  assert unit.sections.len() == 8
  assert unit.sections[1].name == ".text"
  assert unit.sections[7].name == ".shstrtab"
  assert object.symbol_count(unit.symbols) == 4
  assert object.symbol_name(unit.symbols, 2) == "main"
  assert object.symbol_place(unit.symbols, 3) is object.Undefined
  assert unit.first_global == 2
  assert object.relocations_of(unit.relocations[1]) == [object.Relocation(offset: 4, kind: 4, symbol: 3, addend: -4)]
}

test a_parse_owns_section_bytes_and_leaves_table_bytes_empty {
  let unit = parse(build.file(build.sample_spec(false)))?
  assert unit.sections[1].data.len() == 16
  assert unit.sections[3].data == b"\x01\x02\x03\x04\x05\x06\x07\x08"
  for index in [2, 4, 5, 6, 7] {
    assert unit.sections[index].data.is_empty()
  }
}

test a_comment_starting_with_rustc_marks_a_rust_object {
  let spec = build.sample_spec(false)
  assert !(parse(build.file(spec))?.is_rust)
  let comment = build.Section(name: b".comment", kind: abi.SHT_PROGBITS, data: b"rustc version 1.0\0")
  assert (parse(build.file({...spec, sections: spec.sections + [comment]}))?).is_rust
  let other = build.Section(name: b".comment", kind: abi.SHT_PROGBITS, data: b"clang version 18\0")
  assert !(parse(build.file({...spec, sections: spec.sections + [other]}))?.is_rust)
}

pure crel_section(data: Bytes) -> build.Section {
  build.Section(name: b".rela.text", kind: 1073741844, flags: 64, align: 8, link: 5, info: 1, data: data)
}

test reads_a_crel_relocation_table {
  let spec = build.sample_spec(false)
  let unit = parse(build.file(replaced(spec, 1, crel_section(b"\x0c\x27\x03\x04\x7c"))))?
  assert object.relocations_of(unit.relocations[1]) == [object.Relocation(offset: 4, kind: 4, symbol: 3, addend: -4)]
  assert unit.sections[2].kind == abi.SHT_RELA
}

test refuses_crel_defects {
  let spec = build.sample_spec(false)
  assert refuses(build.file(replaced(spec, 1, crel_section(b""))), "the CREL header is empty")
  assert refuses(build.file(replaced(spec, 1, crel_section(b"\x0c"))), "a CREL record is truncated")
  assert refuses(build.file(replaced(spec, 1, crel_section(b"\x0c\x03\x80"))), "symbol delta of CREL relocation 0 is truncated")
  assert refuses(build.file(replaced(spec, 1, crel_section(b"\x0c\x03\xe3\x00\x00"))), "relocation 0 names symbol 99")
  assert refuses(build.file(replaced(spec, 1, crel_section(b"\x0c\x88\x01"))), "relocation 0 lies outside its section")
}

test every_truncation_of_a_crel_table_is_handled {
  let spec = build.sample_spec(false)
  let data = b"\x0c\x27\x03\x04\x7c"
  for cut in range(data.len()) {
    let _ = parse(build.file(replaced(spec, 1, crel_section(data.slice(0, length: cut)))))
  }
}

test reads_a_comdat_group {
  let unit = parse(build.file(build.sample_spec(false)))?
  assert unit.groups == [object.Group(signature: "main", comdat: true, members: [1, 2])]
}

test a_group_that_is_not_comdat_says_so {
  let spec = build.sample_spec(false)
  let plain = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, entry_size: 4, link: 5, info: 2, data: build.words([0, 1]))
  let unit = parse(build.file(replaced(spec, 3, plain)))?
  assert unit.groups == [object.Group(signature: "main", comdat: false, members: [1])]
}

test a_group_named_by_a_section_symbol_takes_the_section_name {
  let spec = build.sample_spec(false)
  let section_named = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, entry_size: 4, link: 5, info: 1, data: build.words([1, 1]))
  let unit = parse(build.file(replaced(spec, 3, section_named)))?
  assert unit.groups[0].signature == ".data"
}

test refuses_group_defects {
  let spec = build.sample_spec(false)
  let flags = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: build.words([2, 1]))
  assert refusal(build.file(replaced(spec, 3, flags))) == "unsupported: t.o: section group flags 2"
  let member = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: build.words([1, 99]))
  assert refuses(build.file(replaced(spec, 3, member)), "names section 99")
  let zero = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: build.words([1, 0]))
  assert refuses(build.file(replaced(spec, 3, zero)), "names section 0")
  let itself = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: build.words([1, 4]))
  assert refuses(build.file(replaced(spec, 3, itself)), "names section 4")
  let odd = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: b"\x01\x00\x00\x00\x01")
  assert refuses(build.file(replaced(spec, 3, odd)), "has size 5")
  let empty = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 2, data: b"")
  assert refuses(build.file(replaced(spec, 3, empty)), "has size 0")
  let symbol = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 9, data: build.words([1, 1]))
  assert refuses(build.file(replaced(spec, 3, symbol)), "names symbol 9")
  let table = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 6, info: 2, data: build.words([1, 1]))
  assert refuses(build.file(replaced(spec, 3, table)), "missing symbol table")
  let unnamed = build.Section(name: b".group", kind: abi.SHT_GROUP, align: 4, link: 5, info: 0, data: build.words([1, 1]))
  assert refuses(build.file(replaced(spec, 3, unnamed)), "has no signature")
}

test reads_extended_section_numbering {
  let unit = parse(build.file(build.sample_spec(true)))?
  assert unit.sections.len() == 9
  assert unit.sections[8].name == ".shstrtab"
  assert unit.sections[0].size == 0
  assert object.symbol_place(unit.symbols, 1) == object.InSection(3)
}

test extended_numbering_makes_the_count_come_from_section_zero {
  let spec = {...build.sample_spec(false), extended: true}
  let unit = parse(build.file(spec))?
  assert unit.sections.len() == 8
  assert unit.sections[7].name == ".shstrtab"
}

test an_extended_symbol_needs_its_table {
  let spec = build.sample_spec(true)
  let without = {...spec, sections: spec.sections[0..6]}
  assert refuses(build.file(without), "no SHT_SYMTAB_SHNDX")
}

test an_extended_table_must_fit_its_symbol_table {
  let spec = build.sample_spec(true)
  let short = build.Section(name: b".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, align: 4, entry_size: 4, link: 5, data: build.words([0, 3]))
  assert refuses(build.file(replaced(spec, 6, short)), "does not match")
  let other = build.Section(name: b".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, align: 4, entry_size: 4, link: 6, data: build.words([0, 3, 0, 0]))
  assert refuses(build.file(replaced(spec, 6, other)), "another symbol table")
  let missing = build.Section(name: b".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, align: 4, entry_size: 4, link: 5, data: build.words([0, 99, 0, 0]))
  assert refuses(build.file(replaced(spec, 6, missing)), "names extended section 99")
  let zero = build.Section(name: b".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, align: 4, entry_size: 4, link: 5, data: build.words([0, 0, 0, 0]))
  assert refuses(build.file(replaced(spec, 6, zero)), "names extended section 0")
}

test sections_beyond_the_ordinary_range_are_numbered_by_the_extension {
  let filler = build.Section(name: b".filler", kind: abi.SHT_NOBITS, flags: 3, size: 4)
  let base = build.sample_spec(true)
  # The section name table lands beyond 0xff00 and is only found through section 0's link.
  let unit = parse(build.file({...base, sections: base.sections + [filler for _ in range(65540)]}))?
  assert unit.sections.len() == 65549
  assert unit.sections[65548].name == ".shstrtab"
  assert unit.sections[65547].name == ".filler"
  assert unit.sections[65547].size == 4
}

test refuses_a_count_over_the_limit_before_reading_the_table {
  let built = build.file(build.sample_spec(true))
  match reader.parse("t.o", built.data, request.Limits(sections: 4)) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "sections"
    else => assert false, "the section limit did not apply"
  }
}

test a_symbol_in_the_reserved_range_is_refused {
  let spec = build.sample_spec(false)
  let symbols = bytes.concat([build.symbol(0, 0, 0, 0, 0), build.symbol(0, 3, 65300, 0, 0)])
  let bad = build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 6, info: 1, data: symbols)
  assert refuses(build.file(replaced(spec, 4, bad)), "names section 65300")
}

test a_name_that_is_not_utf8_is_read_and_stays_distinct {
  let table = build.strings([b"a\xffb", b"a\xef\x9f\xbfb"])
  let symbols = bytes.concat([build.symbol(0, 0, 0, 0, 0), build.symbol(table.offsets[0], 17, 1, 0, 0), build.symbol(table.offsets[1], 17, 1, 0, 0), build.symbol(0, 16, 0, 0, 0)])
  let spec = build.sample_spec(false)
  let renamed = replaced(replaced(spec, 4, build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 6, info: 1, data: symbols)), 5, build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: table.data))
  let unit = parse(build.file(renamed))?
  assert object.symbol_name(unit.symbols, 1) != object.symbol_name(unit.symbols, 2)
  assert names.encode(object.symbol_name(unit.symbols, 1)) == b"a\xffb"
  assert names.encode(object.symbol_name(unit.symbols, 2)) == b"a\xef\x9f\xbfb"
}

test a_section_name_that_is_not_utf8_is_read {
  let spec = build.sample_spec(false)
  let odd = build.Section(name: b".te\x80xt", kind: abi.SHT_PROGBITS, flags: 6, align: 16, data: b"\x90\x90\x90\x90\x90\x90\x90\x90")
  let unit = parse(build.file(replaced(spec, 0, odd)))?
  assert names.encode(unit.sections[1].name) == b".te\x80xt"
}

# An SHF_COMPRESSED section's contents: the compression header (type, size, alignment) and the stream.
pure compressed(kind: Int, size: Int, align: Int, deflated: Bytes) -> Bytes {
  bytes.concat([build.le(kind, 4), build.le(0, 4), build.le(size, 8), build.le(align, 8), deflated])
}

# zlib stream of "hello stored" in a stored block.
const HELLO = b"\x78\x01\x01\x0c\x00\xf3\xff\x68\x65\x6c\x6c\x6f\x20\x73\x74\x6f\x72\x65\x64\x1e\xd5\x04\xc6"

test expands_a_compressed_section {
  let spec = build.sample_spec(false)
  let packed = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, align: 8, data: compressed(1, 12, 4, HELLO))
  let unit = parse(build.file(replaced(spec, 2, packed)))?
  assert unit.sections[3].data == b"hello stored"
  assert unit.sections[3].size == 12
  assert unit.sections[3].align == 4
  assert unit.sections[3].flags == 0
}

test expands_a_zstd_compressed_section {
  let spec = build.sample_spec(false)
  let frame = zstd_writer.compress(3, b"hello stored")?
  let packed = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, align: 8, data: compressed(2, 12, 8, frame))
  let unit = parse(build.file(replaced(spec, 2, packed)))?
  assert unit.sections[3].data == b"hello stored"
  assert unit.sections[3].size == 12
  assert unit.sections[3].align == 8
  assert unit.sections[3].flags == 0
  let flat = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(2, 12, 0, frame))
  assert parse(build.file(replaced(spec, 2, flat)))?.sections[3].align == 1
}

test refuses_compressed_section_defects {
  let spec = build.sample_spec(false)
  let wrong_size = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(1, 11, 1, HELLO))
  assert refuses(build.file(replaced(spec, 2, wrong_size)), "truncated or too long")
  let huge = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(1, 1000000000, 1, HELLO))
  assert refuses(build.file(replaced(spec, 2, huge)), "claims 1000000000 bytes")
  let unknown = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(7, 12, 1, HELLO))
  assert refuses(build.file(replaced(spec, 2, unknown)), "compression type 7")
  let short = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: b"x")
  assert refuses(build.file(replaced(spec, 2, short)), "lies outside its data")
  let loaded = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED + abi.SHF_ALLOC, data: compressed(1, 12, 1, HELLO))
  assert refuses(build.file(replaced(spec, 2, loaded)), "(.debug): allocated section is compressed")
  let bad_zstd = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(2, 12, 1, b"x"))
  assert refuses(build.file(replaced(spec, 2, bad_zstd)), "zstd stream")
  let odd_align = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(2, 12, 3, zstd_writer.compress(3, b"hello stored")?))
  assert refuses(build.file(replaced(spec, 2, odd_align)), "has alignment 3")
  let wrong_zstd = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(2, 1000000000, 1, zstd_writer.compress(3, b"hello stored")?))
  assert refuses(build.file(replaced(spec, 2, wrong_zstd)), "shorter than it says")
  let huge_zstd = build.Section(name: b".debug", kind: abi.SHT_PROGBITS, flags: abi.SHF_COMPRESSED, data: compressed(2, 5000000000, 1, zstd_writer.compress(3, b"hello stored")?))
  assert refuses(build.file(replaced(spec, 2, huge_zstd)), "claims 5000000000 bytes")
}

test refuses_what_it_cannot_read_by_name {
  let spec = build.sample_spec(false)
  let rel = build.Section(name: b".rel.text", kind: abi.SHT_REL, align: 8, entry_size: 16, link: 5, info: 1)
  assert refusal(build.file(replaced(spec, 1, rel))) == "unsupported: t.o: relocations without addends"
  assert refusal(build.file({...spec, machine: 3})) == "unsupported: t.o: machine 3"
}

test refuses_broken_headers {
  let built = build.file(build.sample_spec(false))
  assert refuses(build.Built(data: built.data[..63], hot: []), "not an ELF file")
  assert refuses(build.Built(data: bytes.concat([b"\x00", built.data[1..]]), hot: []), "not an ELF file")
  assert refuses(build.Built(data: built.data[..built.data.len() - 1], hot: []), "lies outside the file")
  let spec = build.sample_spec(false)
  let tables = build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 4, info: 2, data: b"")
  assert refuses(build.file(replaced(spec, 4, tables)), "symbol string table")
}
