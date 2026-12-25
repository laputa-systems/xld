use src.contracts.failure
use src.debug.dwarf
use src.debug.reader
use src.debug.words as w
use src.debug.xxh3

type AttrSpec = {name: Int, form: Int}

pure u8(value: Int) -> Bytes { w.word(value)[0..1] }
pure u16(value: Int) -> Bytes { w.word(value)[0..2] }
pure u32(value: Int) -> Bytes { w.word(value)[0..4] }
pure u64(value: Int) -> Bytes { w.word(value) }

pure uleb(value: Int) -> Bytes {
  var octets: List[Int] = []
  var rest = value
  loop {
    let low = rest.word_and(127)
    rest = rest.word_shr(7)
    if rest == 0 {
      octets += [low]
      break
    }
    octets += [low.word_or(128)]
  }
  bytes.from_ints(octets) ?? b""
}

pure cat(parts: List[Bytes]) -> Bytes {
  bytes.concat(parts)
}

pure abbrev_record(code: Int, tag: Int, children: Bool, attrs: List[AttrSpec]) -> Bytes {
  var parts: List[Bytes] = [uleb(code), uleb(tag), if children { b"\x01" } else { b"\x00" }]
  for attr in attrs { parts += [uleb(attr.name), uleb(attr.form)] }
  parts += [b"\x00\x00"]
  cat(parts)
}

pure compile_unit4(addr_size: Int, abbrev_offset: Int, die: Bytes) -> Bytes {
  let after = cat([u16(4), u32(abbrev_offset), u8(addr_size), die])
  cat([u32(after.len()), after])
}

pure compile_unit5(addr_size: Int, abbrev_offset: Int, die: Bytes) -> Bytes {
  let after = cat([u16(5), u8(1), u8(addr_size), u32(abbrev_offset), die])
  cat([u32(after.len()), after])
}

pure sections(info: Bytes, abbrev: Bytes, ranges: Bytes = b"", addr: Bytes = b"", rnglists: Bytes = b"") -> dwarf.RangeSections {
  dwarf.RangeSections(info: info, abbrev: abbrev, ranges: ranges, addr: addr, rnglists: rnglists)
}

pure error_text(result: Result[List[dwarf.Range], failure.LinkError]) -> Str {
  match result {
    Ok(_) => "ok"
    Err(problem) => problem.message
  }
}

test unit_headers_of_every_dwarf_format {
  let v4 = cat([u32(20), u16(4), u32(64), u8(8)])
  let h4 = dwarf.parse_unit_header(v4, 0)?
  assert h4.version == 4 and h4.offset_size == 4 and h4.address_size == 8
  assert h4.unit_type == 1 and h4.abbrev_offset == 64 and h4.header_size == 11 and h4.size == 24

  let v5 = cat([u32(20), u16(5), u8(1), u8(8), u32(16)])
  let h5 = dwarf.parse_unit_header(v5, 0)?
  assert h5.version == 5 and h5.unit_type == 1 and h5.address_size == 8
  assert h5.abbrev_offset == 16 and h5.header_size == 12 and h5.size == 24

  let skeleton = cat([u32(28), u16(5), u8(4), u8(8), u32(0), u64(4660)])
  let hs = dwarf.parse_unit_header(skeleton, 0)?
  assert hs.unit_type == 4 and hs.header_size == 20 and hs.size == 32

  let type32 = cat([u32(40), u16(5), u8(2), u8(8), u32(32), u64(1234605616436508552), u32(64)])
  let ht = dwarf.parse_unit_header(type32, 0)?
  assert ht.unit_type == 2 and ht.header_size == 24 and ht.size == 44
  assert ht.signature == 1234605616436508552 and ht.type_die_offset == 64 and ht.abbrev_offset == 32

  let type64 = cat([u32(4294967295), u64(60), u16(5), u8(2), u8(8), u64(256), u64(72623859790382856), u64(128)])
  let h64 = dwarf.parse_unit_header(type64, 0)?
  assert h64.offset_size == 8 and h64.version == 5 and h64.unit_type == 2
  assert h64.abbrev_offset == 256 and h64.signature == 72623859790382856
  assert h64.type_die_offset == 128 and h64.header_size == 40 and h64.size == 72

  let bad = cat([u32(20), u16(6), u32(0), u8(8)])
  match dwarf.parse_unit_header(bad, 0) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--gdb-index: DWARF version 6 is not supported"
  }
  let short = cat([u32(20), u16(4)])
  match dwarf.parse_unit_header(short, 0) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--gdb-index: truncated debug info"
  }
}

test contiguous_range_uses_high_pc_form {
  let abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 1), AttrSpec(name: 18, form: 6)])
  let die = cat([uleb(1), u64(4096), u32(32)])
  let info = compile_unit4(8, 0, die)
  assert dwarf.address_ranges(sections(info, abbrev), 0)? == [dwarf.Range(start: 4096, end: 4128)]

  let addr_abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 1), AttrSpec(name: 18, form: 1)])
  let addr_die = cat([uleb(1), u64(8192), u64(8256)])
  let addr_info = compile_unit4(8, 0, addr_die)
  assert dwarf.address_ranges(sections(addr_info, addr_abbrev), 0)? == [dwarf.Range(start: 8192, end: 8256)]
}

test address_table_forms_resolve_through_addr_base {
  let abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 41), AttrSpec(name: 18, form: 11), AttrSpec(name: 115, form: 6)])
  let die = cat([uleb(1), u8(1), u8(32), u32(0)])
  let info = compile_unit5(8, 0, die)
  let addr = cat([u64(8192), u64(8256)])
  assert dwarf.address_ranges(sections(info, abbrev, addr: addr), 0)? == [dwarf.Range(start: 8256, end: 8288)]
  let broken = cat([uleb(1), u8(1), u8(32)])
  let broken_info = compile_unit5(8, 0, broken)
  assert error_text(dwarf.address_ranges(sections(broken_info, abbrev), 0)) == "--gdb-index: truncated debug info"
}

test dwarf4_range_lists_add_their_base {
  let abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 1), AttrSpec(name: 85, form: 23)])
  let die = cat([uleb(1), u64(4096), u32(0)])
  let info = compile_unit4(8, 0, die)
  let ranges = cat([u64(16), u64(32), u64(-1), u64(8192), u64(0), u64(48), u64(0), u64(0)])
  assert dwarf.address_ranges(sections(info, abbrev, ranges: ranges), 0)? == [
    dwarf.Range(start: 4112, end: 4128),
    dwarf.Range(start: 8192, end: 8240),
  ]
}

test dwarf5_rnglists_sec_offset_reads_each_entry_kind {
  let abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 115, form: 6), AttrSpec(name: 85, form: 23)])
  let die = cat([uleb(1), u32(0), u32(0)])
  let info = compile_unit5(8, 0, die)
  let addr = cat([u64(20480)])
  let rnglists = cat([
    u8(7), u64(12288), uleb(48),
    u8(5), u64(16384),
    u8(4), uleb(16), uleb(32),
    u8(1), uleb(0),
    u8(4), uleb(1), uleb(2),
    u8(0),
  ])
  assert dwarf.address_ranges(sections(info, abbrev, addr: addr, rnglists: rnglists), 0)? == [
    dwarf.Range(start: 12288, end: 12336),
    dwarf.Range(start: 16400, end: 16416),
    dwarf.Range(start: 20481, end: 20482),
  ]
}

test dwarf5_rnglistx_follows_the_offset_table {
  let abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 116, form: 6), AttrSpec(name: 85, form: 35)])
  let die = cat([uleb(1), u32(0), uleb(1)])
  let info = compile_unit5(8, 0, die)
  let rnglists = cat([u32(0), u32(8), u8(6), u64(24576), u64(24608), u8(0)])
  assert dwarf.address_ranges(sections(info, abbrev, rnglists: rnglists), 0)? == [dwarf.Range(start: 24576, end: 24608)]
  let without_base = abbrev_record(1, 17, false, [AttrSpec(name: 85, form: 35)])
  let missing = cat([uleb(1), uleb(1)])
  let missing_info = compile_unit5(8, 0, missing)
  assert error_text(dwarf.address_ranges(sections(missing_info, without_base, rnglists: rnglists), 0)) == "--gdb-index: missing DW_AT_rnglists_base"
}

test damaged_units_report_the_donor_text {
  let low = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 11), AttrSpec(name: 18, form: 11)])
  let low_die = cat([uleb(1), u8(1), u8(1)])
  let low_info = compile_unit4(8, 0, low_die)
  assert error_text(dwarf.address_ranges(sections(low_info, low), 0)) == "--gdb-index: unhandled form for DW_AT_low_pc: 0xb"

  let high = abbrev_record(1, 17, false, [AttrSpec(name: 17, form: 1), AttrSpec(name: 18, form: 13)])
  let high_die = cat([uleb(1), u64(4096), u8(1)])
  let high_info = compile_unit4(8, 0, high_die)
  assert error_text(dwarf.address_ranges(sections(high_info, high), 0)) == "--gdb-index: unhandled form for DW_AT_high_pc: 0xd"

  let wrong = abbrev_record(1, 19, false, [AttrSpec(name: 17, form: 1)])
  let wrong_info = compile_unit4(8, 0, cat([uleb(1), u64(0)]))
  assert error_text(dwarf.address_ranges(sections(wrong_info, wrong), 0)) == "--gdb-index: the first entry's tag is not DW_TAG_compile_unit/DW_TAG_skeleton_unit but 0x13"

  let bad_size_info = compile_unit4(4, 0, cat([uleb(1), u32(0)]))
  assert error_text(dwarf.address_ranges(sections(bad_size_info, wrong), 0)) == "--gdb-index: unsupported address size 4"

  let kind_abbrev = abbrev_record(1, 17, false, [AttrSpec(name: 85, form: 23)])
  let kind_info = compile_unit5(8, 0, cat([uleb(1), u32(0)]))
  let bad_list = cat([u8(66)])
  assert error_text(dwarf.address_ranges(sections(kind_info, kind_abbrev, rnglists: bad_list), 0)) == "--gdb-index: unknown .debug_rnglists entry kind: 0x42"

  let unknown_form = abbrev_record(1, 17, false, [AttrSpec(name: 37, form: 2)])
  let unknown_info = compile_unit4(8, 0, cat([uleb(1)]))
  assert error_text(dwarf.address_ranges(sections(unknown_info, unknown_form), 0)) == "--gdb-index: unhandled debug info form: 0x2"
}

test type_unit_names_are_qualified_by_their_scopes {
  let abbrev = cat([
    abbrev_record(1, 17, true, [AttrSpec(name: 19, form: 11)]),
    abbrev_record(2, 57, true, [AttrSpec(name: 3, form: 8)]),
    abbrev_record(3, 19, false, [AttrSpec(name: 3, form: 8)]),
    abbrev_record(4, 19, false, [AttrSpec(name: 3, form: 8), AttrSpec(name: 71, form: 19)]),
  ])
  let die = cat([
    uleb(1), u8(4),
    uleb(2), b"ns\0",
    uleb(3), b"Foo\0",
    u8(0),
    uleb(4), b"Foo\0", u32(30),
    u8(0),
  ])
  let header = cat([u16(5), u8(2), u8(8), u32(0), u64(1234605616436508552), u32(36)])
  let contents = cat([u32(header.len() + die.len()), header, die])
  let hdr = dwarf.parse_unit_header(contents, 0)?
  let input = dwarf.DebugInfoInput(shndx: 1, contents: contents, relocations: [])
  let secs = dwarf.TypeUnitSections(abbrev: abbrev, str: b"", str_offsets: b"", str_offsets_relocations: [])
  let found = dwarf.read_type_name(secs, input, 0, hdr)?
  assert found != null
  let record = found ?? dwarf.name_record(0, 0, b"")
  assert record.name == b"ns::Foo"
  let expected = xxh3.of(b"ns::Foo").word_and(72057594037927935)
  assert record.hash == expected and record.kind == 16

  let anon_abbrev = cat([
    abbrev_record(1, 17, true, [AttrSpec(name: 19, form: 11)]),
    abbrev_record(2, 57, true, []),
    abbrev_record(3, 19, false, [AttrSpec(name: 3, form: 8)]),
  ])
  let anon_die = cat([uleb(1), u8(4), uleb(2), uleb(3), b"Bar\0", u8(0), u8(0)])
  let anon_header = cat([u16(5), u8(2), u8(8), u32(0), u64(1), u32(27)])
  let anon_contents = cat([u32(anon_header.len() + anon_die.len()), anon_header, anon_die])
  let anon_hdr = dwarf.parse_unit_header(anon_contents, 0)?
  let anon_input = dwarf.DebugInfoInput(shndx: 1, contents: anon_contents, relocations: [])
  let anon_secs = dwarf.TypeUnitSections(abbrev: anon_abbrev, str: b"", str_offsets: b"", str_offsets_relocations: [])
  let anon_found = dwarf.read_type_name(anon_secs, anon_input, 0, anon_hdr)?
  assert anon_found != null
  let anon_record = anon_found ?? dwarf.name_record(0, 0, b"")
  assert anon_record.name == b"(anonymous namespace)::Bar"
  assert anon_record.kind == 16
}
