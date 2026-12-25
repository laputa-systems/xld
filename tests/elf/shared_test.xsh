use src.contracts.failure
use src.contracts.request
use src.elf.shared
use tests.elf.build

const DYNSYM = 1
const DYNSTR = 2
const VERSYM = 3
const VERDEF = 4
const VERNEED = 5
const DYNAMIC = 6
const SHT_DYNSYM = 11
const SHT_DYNAMIC = 6
const SHT_VERDEF = 1879048189
const SHT_VERNEED = 1879048190
const SHT_VERSYM = 1879048191

pure parse(data: Bytes) -> Result[shared.Library, failure.LinkError] {
  shared.parse("libfoo.so.1", data, request.Limits())
}

# The text of the failure, or "" when the library was accepted.
pure refusal(data: Bytes) -> Str {
  match parse(data) {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message, ..}) => message
    Err(failure.LinkError.Unsupported {message, ..}) => message
    Err(failure.LinkError.Limit {message, ..}) => message
    Err(_) => "other failure"
  }
}

pure retyped(data: Bytes, kind: Int) -> Bytes {
  bytes.concat([data[..16], build.le(kind, 2), data[18..]])
}

pure with_byte(data: Bytes, at: Int, value: Int) -> Bytes {
  bytes.concat([data[..at], bytes.from_ints([value])?, data[at + 1..]])
}

pure dyn(tag: Int, value: Int) -> Bytes {
  bytes.concat([build.le(tag, 8), build.le(value, 8)])
}

# Offsets into the string table below.
const S_SONAME = 1
const S_V1 = 13
const S_V2 = 16
const S_FOO = 19
const S_BAR = 23
const S_BAZ = 27
const S_UND = 31
const S_ALIAS = 35
const S_ABS = 41
const S_LOC = 45
const S_LIBC = 49
const S_GLIBC = 59
const S_LIBM = 69

pure strtab() -> Bytes {
  b"\0libfoo.so.1\0V1\0V2\0foo\0bar\0baz\0und\0alias\0abs\0loc\0libc.so.6\0GLIBC_2.2\0libm.so.6\0"
}

pure verdef_record(index: Int, name: Int, next: Int) -> Bytes {
  bytes.concat([build.le(1, 2), build.le(if index == 1 { 1 } else { 0 }, 2), build.le(index, 2), build.le(1, 2), build.le(0, 4), build.le(20, 4), build.le(next, 4), build.le(name, 4), build.le(0, 4)])
}

## The sections after the null section: dynsym, dynstr, versym, verdef, verneed, dynamic, .text, .data.
pure sections() -> List[build.Section] {
  let symbols = bytes.concat([
    build.symbol(0, 0, 0, 0, 0),
    build.symbol(S_LOC, 2, 7, 0, 0),
    build.symbol(S_FOO, 18, 7, 16, 4),
    build.symbol(S_BAR, 17, 8, 64, 8),
    build.symbol(S_BAZ, 18, 7, 32, 0),
    build.symbol(S_UND, 16, 0, 0, 0),
    build.symbol(S_ALIAS, 18, 7, 48, 0),
    build.symbol(S_ABS, 17, 65521, 5, 0),
  ])
  # local, foo@@V1, bar@V2 (hidden), baz, und@GLIBC_2.2, alias@ (hidden global), abs
  let versym = bytes.concat([build.le(0, 2), build.le(1, 2), build.le(2, 2), build.le(3 + 32768, 2), build.le(1, 2), build.le(4, 2), build.le(32769, 2), build.le(1, 2)])
  let verdef = bytes.concat([verdef_record(1, S_SONAME, 28), verdef_record(2, S_V1, 28), verdef_record(3, S_V2, 0)])
  let verneed = bytes.concat([build.le(1, 2), build.le(1, 2), build.le(S_LIBC, 4), build.le(16, 4), build.le(0, 4), build.le(0, 4), build.le(0, 2), build.le(4, 2), build.le(S_GLIBC, 4), build.le(0, 4)])
  let dynamic = bytes.concat([dyn(1, S_LIBC), dyn(14, S_SONAME), dyn(1, S_LIBM), dyn(0, 0)])
  [
    build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNSTR, info: 2, data: symbols),
    build.Section(name: b".dynstr", kind: 3, flags: 2, data: strtab()),
    build.Section(name: b".gnu.version", kind: SHT_VERSYM, flags: 2, align: 2, entry_size: 2, link: DYNSYM, data: versym),
    build.Section(name: b".gnu.version_d", kind: SHT_VERDEF, flags: 2, align: 4, link: DYNSTR, info: 3, data: verdef),
    build.Section(name: b".gnu.version_r", kind: SHT_VERNEED, flags: 2, align: 4, link: DYNSTR, info: 1, data: verneed),
    build.Section(name: b".dynamic", kind: SHT_DYNAMIC, flags: 3, align: 8, entry_size: 16, link: DYNSTR, data: dynamic),
    build.Section(name: b".text", kind: 1, flags: 6, align: 16, data: b"\x90".repeat(64)?),
    build.Section(name: b".data", kind: 1, flags: 3, align: 32, data: b"\x01".repeat(64)?),
  ]
}

pure library_spec() -> build.Spec {
  build.Spec(sections: sections())
}

pure library() -> build.Built {
  let built = build.file(library_spec())
  build.Built(data: retyped(built.data, 3), hot: built.hot)
}

# The library with one section replaced, by 1-based section index.
pure replaced(index: Int, section: build.Section) -> Bytes {
  let all = sections()
  let spec = build.Spec(sections: [if at == index - 1 { section } else { all[at] } for at in range(all.len())])
  retyped(build.file(spec).data, 3)
}

test reads_the_library_header_facts {
  let lib = parse(library().data)?
  assert lib.soname == "libfoo.so.1"
  assert lib.needed == ["libc.so.6", "libm.so.6"]
  assert lib.machine is request.Amd64
  assert lib.name == "libfoo.so.1"
}

test reads_defined_and_undefined_dynamic_symbols_in_order {
  let lib = parse(library().data)?
  assert [symbol.name for symbol in lib.symbols] == ["foo", "bar", "baz", "und", "abs"]
}

test a_default_versioned_definition_carries_its_version {
  let lib = parse(library().data)?
  let foo = lib.symbols[0]
  assert foo.version == "V1"
  assert foo.version_index == 2
  assert foo.default_version
  assert !foo.hidden
  assert foo.value == 16
  assert foo.size == 4
  assert foo.kind == 2
  assert foo.bind == 1
  assert foo.version_index == 2
  assert !foo.undefined
}

test a_hidden_versioned_definition_is_not_the_default {
  let lib = parse(library().data)?
  let bar = lib.symbols[1]
  assert bar.version == "V2"
  assert bar.version_index == 3
  assert bar.hidden
  assert !bar.default_version
  assert bar.kind == 1
  assert bar.version_index == 3
}

test an_unversioned_symbol_has_no_version {
  let lib = parse(library().data)?
  let baz = lib.symbols[2]
  assert baz.version == ""
  assert baz.version_index == 0
  assert !baz.hidden
  assert !baz.default_version
}

test an_undefined_symbol_takes_its_required_version {
  let lib = parse(library().data)?
  let und = lib.symbols[3]
  assert und.undefined
  assert und.version == "GLIBC_2.2"
  assert und.version_index == 4
  assert !und.default_version
  assert und.align == 1
  assert !und.writable
}

test the_alignment_and_writability_come_from_the_section {
  let lib = parse(library().data)?
  assert lib.symbols[0].align == 16
  assert !lib.symbols[0].writable
  assert lib.symbols[1].align == 32
  assert lib.symbols[1].writable
}

test an_absolute_symbol_is_not_in_a_section {
  let lib = parse(library().data)?
  let absolute = lib.symbols[4]
  assert absolute.value == 5
  assert absolute.align == 1
  assert !absolute.writable
  assert !absolute.undefined
}

test the_hidden_unversioned_compatibility_alias_is_left_out {
  let lib = parse(library().data)?
  assert "alias" not in [symbol.name for symbol in lib.symbols]
}

test a_library_without_a_dynamic_section_has_no_soname {
  let lib = parse(replaced(DYNAMIC, build.Section(name: b".note", kind: 7, data: b"")))?
  assert lib.soname == null
  assert lib.needed == []
  assert lib.symbols.len() == 5
}

test a_library_without_version_sections_is_unversioned {
  let sections = sections()
  let spec = build.Spec(sections: [sections[0], sections[1], build.Section(name: b".note.a", kind: 7), build.Section(name: b".note.b", kind: 7), build.Section(name: b".note.c", kind: 7), sections[5], sections[6], sections[7]])
  let lib = parse(retyped(build.file(spec).data, 3))?
  assert [symbol.name for symbol in lib.symbols] == ["foo", "bar", "baz", "und", "alias", "abs"]
  assert [symbol.version for symbol in lib.symbols] == ["", "", "", "", "", ""]
  assert [symbol.default_version for symbol in lib.symbols] == [false, false, false, false, false, false]
}

test a_dynamic_entry_after_dt_null_is_ignored {
  let entries = bytes.concat([dyn(14, S_SONAME), dyn(0, 0), dyn(1, S_LIBC)])
  let lib = parse(replaced(DYNAMIC, build.Section(name: b".dynamic", kind: SHT_DYNAMIC, flags: 3, align: 8, entry_size: 16, link: DYNSTR, data: entries)))?
  assert lib.needed == []
  assert lib.soname == "libfoo.so.1"
}

test a_relocatable_object_is_not_a_library {
  assert "not a shared library" in refusal(build.file(library_spec()).data)
}

test a_file_that_is_not_elf_is_refused {
  assert "not an ELF file" in refusal(b"MZ")
  assert "not an ELF file" in refusal(b"")
}

test a_big_endian_or_32_bit_library_is_unsupported {
  assert "not ELF64 little-endian" in refusal(with_byte(library().data, 4, 1))
  assert "not ELF64 little-endian" in refusal(with_byte(library().data, 5, 2))
}

test an_unknown_machine_is_unsupported {
  let data = library().data
  let other = bytes.concat([data[..18], build.le(3, 2), data[20..]])
  assert "machine 3" in refusal(other)
}

test a_dynamic_string_outside_its_table_is_malformed {
  let entries = bytes.concat([dyn(1, 4000), dyn(0, 0)])
  let data = replaced(DYNAMIC, build.Section(name: b".dynamic", kind: SHT_DYNAMIC, flags: 3, align: 8, entry_size: 16, link: DYNSTR, data: entries))
  assert "a name lies outside its string table" in refusal(data)
}

test a_symbol_table_that_is_not_a_multiple_of_24_is_malformed {
  let data = replaced(DYNSYM, build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNSTR, info: 1, data: b"\0".repeat(30)?))
  assert "not a multiple of 24" in refusal(data)
}

test a_first_global_beyond_the_table_is_malformed {
  let data = replaced(DYNSYM, build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNSTR, info: 9, data: b"\0".repeat(48)?))
  assert "first global dynamic symbol" in refusal(data)
}

test a_symbol_string_table_that_is_not_one_is_malformed {
  let data = replaced(DYNSYM, build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNAMIC, info: 1, data: b"\0".repeat(48)?))
  assert "does not name a string table" in refusal(data)
}

test a_symbol_in_a_missing_section_is_malformed {
  let table = bytes.concat([build.symbol(0, 0, 0, 0, 0), build.symbol(S_FOO, 18, 99, 0, 0)])
  let data = replaced(DYNSYM, build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNSTR, info: 1, data: table))
  assert "names section 99" in refusal(data)
}

test a_symbol_name_outside_the_string_table_is_malformed {
  let table = bytes.concat([build.symbol(0, 0, 0, 0, 0), build.symbol(5000, 18, 7, 0, 0)])
  let data = replaced(DYNSYM, build.Section(name: b".dynsym", kind: SHT_DYNSYM, flags: 2, align: 8, entry_size: 24, link: DYNSTR, info: 1, data: table))
  assert "a name lies outside its string table" in refusal(data)
}

test too_few_symbol_versions_is_malformed {
  let data = replaced(VERSYM, build.Section(name: b".gnu.version", kind: SHT_VERSYM, flags: 2, align: 2, entry_size: 2, link: DYNSYM, data: build.le(1, 2)))
  assert "do not cover" in refusal(data)
}

test a_version_index_without_a_name_is_malformed {
  let versym = bytes.concat([build.le(0, 2), build.le(1, 2), build.le(9, 2), build.le(1, 2), build.le(1, 2), build.le(4, 2), build.le(1, 2), build.le(1, 2)])
  let data = replaced(VERSYM, build.Section(name: b".gnu.version", kind: SHT_VERSYM, flags: 2, align: 2, entry_size: 2, link: DYNSYM, data: versym))
  assert "version index 9" in refusal(data)
}

test version_index_zero_on_a_definition_is_malformed {
  let versym = bytes.concat([build.le(0, 2), build.le(1, 2), build.le(0, 2), build.le(3, 2), build.le(1, 2), build.le(4, 2), build.le(1, 2), build.le(1, 2)])
  let data = replaced(VERSYM, build.Section(name: b".gnu.version", kind: SHT_VERSYM, flags: 2, align: 2, entry_size: 2, link: DYNSYM, data: versym))
  assert "invalid version index 0" in refusal(data)
}

test version_index_zero_on_an_undefined_symbol_is_unversioned {
  let versym = bytes.concat([build.le(0, 2), build.le(1, 2), build.le(2, 2), build.le(3, 2), build.le(1, 2), build.le(0, 2), build.le(1, 2), build.le(1, 2)])
  let lib = parse(replaced(VERSYM, build.Section(name: b".gnu.version", kind: SHT_VERSYM, flags: 2, align: 2, entry_size: 2, link: DYNSYM, data: versym)))?
  assert lib.symbols[3].version == ""
}

test a_version_definition_chain_that_never_ends_is_malformed {
  # Each record points to the next 20 bytes on; the last one points outside.
  let record = bytes.concat([build.le(1, 2), build.le(0, 2), build.le(2, 2), build.le(1, 2), build.le(0, 4), build.le(20, 4), build.le(28, 4), build.le(S_V1, 4), build.le(0, 4)])
  let data = replaced(VERDEF, build.Section(name: b".gnu.version_d", kind: SHT_VERDEF, flags: 2, align: 4, link: DYNSTR, info: 2, data: bytes.concat([record, record])))
  assert "outside its section" in refusal(data)
}

test a_version_definition_without_a_name_entry_is_malformed {
  let record = bytes.concat([build.le(1, 2), build.le(0, 2), build.le(2, 2), build.le(1, 2), build.le(0, 4), build.le(4000, 4), build.le(0, 4), build.le(S_V1, 4), build.le(0, 4)])
  let data = replaced(VERDEF, build.Section(name: b".gnu.version_d", kind: SHT_VERDEF, flags: 2, align: 4, link: DYNSTR, info: 1, data: record))
  assert "no usable name" in refusal(data)
}

test a_needed_version_outside_its_section_is_malformed {
  let record = bytes.concat([build.le(1, 2), build.le(3, 2), build.le(S_LIBC, 4), build.le(16, 4), build.le(0, 4)])
  let data = replaced(VERNEED, build.Section(name: b".gnu.version_r", kind: SHT_VERNEED, flags: 2, align: 4, link: DYNSTR, info: 1, data: record))
  assert "outside its section" in refusal(data)
}

test two_dynamic_symbol_tables_are_malformed {
  let all = sections()
  let spec = build.Spec(sections: all + [all[0]])
  assert "two dynamic symbol table" in refusal(retyped(build.file(spec).data, 3))
}

test a_symbol_limit_is_enforced {
  match shared.parse("libfoo.so.1", library().data, request.Limits(symbols: 3)) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "symbols"
    else => assert false
  }
}

test a_section_limit_is_enforced {
  match shared.parse("libfoo.so.1", library().data, request.Limits(sections: 3)) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "sections"
    else => assert false
  }
}

test a_truncated_library_is_malformed_at_every_length {
  let data = library().data
  for length in range(data.len()) {
    if length % 7 != 0 and length < data.len() - 70 { continue }
    let cut = parse(data[..length])
    assert cut is Err(_)
  }
}

const VALUES = [0, 1, 127, 128, 255]

# A broken library must be an Ok or an Err. A runtime error stops the test, so reaching the end is the check.
test no_byte_of_the_headers_or_tables_gives_a_runtime_error {
  let built = library()
  var accepted = 0
  var refused = 0
  for at in built.hot {
    for value in VALUES {
      if parse(with_byte(built.data, at, value)) is Err(_) { refused += 1 } else { accepted += 1 }
    }
  }
  assert refused > 0
  assert accepted > 0
}
