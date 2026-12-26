use src.contracts.abi
use src.contracts.failure
use src.contracts.request
use src.link
use tests.elf.build

pure u(data: Bytes, at: Int, width: Int) -> Int {
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

type Row = {name: Str, size: Int, offset: Int}

pure cstr(data: Bytes, at: Int) -> Str {
  let end = data.find(b"\0", start: at) ?? at
  data[at..end].utf8() ?? "?"
}

pure rows(image: Bytes) -> List[Row] {
  let table = u(image, 40, 8)
  let count = u(image, 60, 2)
  let names_at = table + u(image, 62, 2) * 64
  let strings_at = u(image, names_at + 24, 8)
  let strings_len = u(image, names_at + 32, 8)
  let strings = image[strings_at..strings_at + strings_len]
  var found: List[Row] = []
  for index in range(count) {
    let at = table + index * 64
    found += [Row(name: cstr(strings, u(image, at, 4)), size: u(image, at + 32, 8), offset: u(image, at + 24, 8))]
  }
  found
}

pure section(image: Bytes, name: Str) -> Bytes {
  for row in rows(image) {
    if row.name == name { return image[row.offset..row.offset + row.size] }
  }
  b""
}

pure abbrev_bytes() -> Bytes {
  let root = bytes.concat([b"\x01", b"\x11\x01", b"\x03\x08", b"\x00\x00"])
  let leaf = bytes.concat([b"\x02", b"\x2e\x00", b"\x03\x08", b"\x11\x01", b"\x12\x07", b"\x01\x13", b"\x00\x00"])
  let called = bytes.concat([b"\x03", b"\x2e\x00", b"\x03\x08", b"\x11\x01", b"\x12\x07", b"\x49\x13", b"\x01\x13", b"\x00\x00"])
  let base = bytes.concat([b"\x04", b"\x24\x00", b"\x03\x08", b"\x00\x00"])
  bytes.concat([root, leaf, called, base, b"\x00"])
}

# One DWARF 4 CU with a dead and a live subprogram and a base type referenced forward.
pure info_bytes() -> Bytes {
  let root = bytes.concat([b"\x01", b"x.c\0"])
  let dead = bytes.concat([b"\x02", b"dead\0", build.le(0, 8), build.le(8, 8), build.le(0, 4)])
  let head = 11
  let base_at = head + root.len() + dead.len() + 1 + 5 + 8 + 8 + 4 + 4
  let live = bytes.concat([b"\x03", b"live\0", build.le(4096, 8), build.le(8, 8), build.le(base_at, 4), build.le(0, 4)])
  let base = bytes.concat([b"\x04", b"int\0"])
  let body = bytes.concat([root, dead, live, base, b"\0"])
  bytes.concat([build.le(7 + body.len(), 4), build.le(4, 2), build.le(0, 4), build.le(8, 1), body])
}

pure object_bytes() -> Bytes {
  let names = build.strings([b"main"])
  let symbols = bytes.concat([
    build.symbol(0, 0, 0, 0, 0),
    build.symbol(0, 3, 1, 0, 0),
    build.symbol(names.offsets[0], 18, 1, 0, 12),
  ])
  let sections = [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90".repeat(16) ?? b""),
    build.Section(name: b".debug_abbrev", kind: abi.SHT_PROGBITS, data: abbrev_bytes()),
    build.Section(name: b".debug_info", kind: abi.SHT_PROGBITS, data: info_bytes()),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 5, info: 2, data: symbols),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: names.data),
  ]
  build.file(build.Spec(sections: sections)).data
}

proc linked(path: Str, compact: Bool, gdb: Bool) -> Result[Bytes, failure.LinkError] {
  link.build(request.Request(inputs: [request.File(path)], limits: request.Limits(), entry: "main", compact_debug: compact, gdb_index: gdb))
}

test compacts_forms_and_drops_a_discarded_subprogram {
  tempdir dir {
    let path = f"{dir}/a.o"
    fp"{path}".write(object_bytes())?
    let plain = linked(path, false, false)?
    let compacted = linked(path, true, false)?
    let before = section(plain, ".debug_info")
    let after = section(compacted, ".debug_info")
    assert b"dead\0" in before
    assert b"dead\0" not in after
    assert b"live\0" in after
    assert b"int\0" in after
    assert after.len() < before.len()
    assert u(after, 0, 4) + 4 == after.len()
  }
}

test updates_the_index_unit_offsets_and_sizes_after_compaction {
  tempdir dir {
    let path = f"{dir}/a.o"
    fp"{path}".write(object_bytes())?
    let image = linked(path, true, true)?
    let info = section(image, ".debug_info")
    let index = section(image, ".gdb_index")
    assert index.len() > 24
    assert u(index, 0, 4) == 7
    assert u(index, 24, 8) == 0
    assert u(index, 32, 8) == info.len()
  }
}
