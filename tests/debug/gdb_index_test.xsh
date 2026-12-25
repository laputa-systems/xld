use src.contracts.abi
use src.contracts.failure
use src.contracts.request
use src.link
use tests.elf.build

type Row = {name: Str, kind: Int, flags: Int, address: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

pure u(data: Bytes, at: Int, width: Int) -> Int {
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

pure cstr(data: Bytes, at: Int) -> Str {
  let end = data.find(b"\0", start: at) ?? at
  (data[at..end].utf8() ?? "?")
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
    found += [Row(
      name: cstr(strings, u(image, at, 4)), kind: u(image, at + 4, 4), flags: u(image, at + 8, 8),
      address: u(image, at + 16, 8), offset: u(image, at + 24, 8), size: u(image, at + 32, 8),
      link: u(image, at + 40, 4), info: u(image, at + 44, 4), align: u(image, at + 48, 8), entry_size: u(image, at + 56, 8),
    )]
  }
  found
}

pure named(all: List[Row], name: Str) -> Row? {
  for row in all {
    if row.name == name { return row }
  }
  null
}

pure section_names(image: Bytes) -> List[Str] {
  [row.name for row in rows(image)]
}

pure gdb_hash(name: Bytes) -> Int {
  var hash = 0
  for index in range(name.len()) {
    var c = name.byte_at(index) ?? 0
    if c >= 65 and c <= 90 { c += 32 }
    hash = (hash * 67 + c - 113).word_and(4294967295)
  }
  hash
}

pure debug_info(version: Int) -> Bytes {
  let header = if version == 5 {
    bytes.concat([build.le(5, 2), build.le(1, 1), build.le(8, 1), build.le(0, 4)])
  } else {
    bytes.concat([build.le(version, 2), build.le(0, 4), build.le(8, 1)])
  }
  let die = bytes.concat([b"\x01", build.le(0, 8), build.le(8, 4)])
  let body = bytes.concat([header, die])
  bytes.concat([build.le(body.len(), 4), body])
}

pure pubnames_set(name: Bytes, kind: Int) -> Bytes {
  let tuple = bytes.concat([build.le(32, 4), build.le(kind, 1), name, b"\0"])
  let after = bytes.concat([build.le(2, 2), build.le(0, 4), build.le(24, 4), tuple, build.le(0, 4)])
  bytes.concat([build.le(after.len(), 4), after])
}

# Sections: 1 .text, 2 .debug_abbrev, 3 .debug_info, 4 .rela.debug_info, 5 .debug_gnu_pubnames,
# 6 .rela.debug_gnu_pubnames, 7 .debug_gnu_pubtypes, 8 .rela.debug_gnu_pubtypes, 9 .symtab, 10 .strtab.
# Symbols: 1 is the .text section, 2 the .debug_info section, 3 is main.
pure debug_object(version: Int, pubnames_relocation: Bool) -> Bytes {
  let abbrev = b"\x01\x11\x00\x11\x01\x12\x06\x00\x00\x00"
  let info = debug_info(version)
  let low_pc_at = if version == 5 { 13 } else { 12 }
  let strings = build.strings([b"main"])
  let symbols = bytes.concat([
    build.symbol(0, 0, 0, 0, 0),
    build.symbol(0, 3, 1, 0, 0),
    build.symbol(0, 3, 3, 0, 0),
    build.symbol(1, 18, 1, 0, 8),
  ])
  let rela_info = build.rela(low_pc_at, 1, 1, 0)
  let rela_name = if pubnames_relocation { build.rela(6, 2, 10, 0) } else { b"" }
  let sections = [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90".repeat(16) ?? b""),
    build.Section(name: b".debug_abbrev", kind: abi.SHT_PROGBITS, data: abbrev),
    build.Section(name: b".debug_info", kind: abi.SHT_PROGBITS, data: info),
    build.Section(name: b".rela.debug_info", kind: abi.SHT_RELA, align: 8, entry_size: 24, link: 9, info: 3, data: rela_info),
    build.Section(name: b".debug_gnu_pubnames", kind: abi.SHT_PROGBITS, data: pubnames_set(b"alpha", 0)),
    build.Section(name: b".rela.debug_gnu_pubnames", kind: abi.SHT_RELA, align: 8, entry_size: 24, link: 9, info: 5, data: rela_name),
    build.Section(name: b".debug_gnu_pubtypes", kind: abi.SHT_PROGBITS, data: pubnames_set(b"Thing", 16)),
    build.Section(name: b".rela.debug_gnu_pubtypes", kind: abi.SHT_RELA, align: 8, entry_size: 24, link: 9, info: 7, data: build.rela(6, 2, 10, 0)),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 10, info: 3, data: symbols),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: strings.data),
  ]
  build.file(build.Spec(sections: sections)).data
}

# Sections: 1 .text, 2 .symtab, 3 .strtab; main is symbol 2.
pure plain_object() -> Bytes {
  let strings = build.strings([b"main"])
  let symbols = bytes.concat([
    build.symbol(0, 0, 0, 0, 0),
    build.symbol(0, 3, 1, 0, 0),
    build.symbol(1, 18, 1, 0, 8),
  ])
  let sections = [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90".repeat(16) ?? b""),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 3, info: 2, data: symbols),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: strings.data),
  ]
  build.file(build.Spec(sections: sections)).data
}

# Sections: 1 .text, 2 the extra section at data, 3 .symtab, 4 .strtab.
pure object_with_section(section_name: Bytes, data: Bytes) -> Bytes {
  let strings = build.strings([b"main"])
  let symbols = bytes.concat([
    build.symbol(0, 0, 0, 0, 0),
    build.symbol(0, 3, 1, 0, 0),
    build.symbol(1, 18, 1, 0, 8),
  ])
  let sections = [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90".repeat(16) ?? b""),
    build.Section(name: section_name, kind: abi.SHT_PROGBITS, data: data),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 4, info: 2, data: symbols),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: strings.data),
  ]
  build.file(build.Spec(sections: sections)).data
}

pure failure_of(result: Result[Bytes, failure.LinkError]) -> Str {
  match result {
    Ok(_) => ""
    Err(problem) => problem.message
  }
}

proc link_image(path: Str, gdb: Bool) -> Result[Bytes, failure.LinkError] {
  link.build(request.Request(inputs: [request.File(path)], limits: request.Limits(), entry: "main", gdb_index: gdb))
}

test links_debug_info_into_a_version_7_index {
  tempdir dir {
    for version in [4, 5] {
      let path = f"{dir}/v{version}.o"
      fp"{path}".write(debug_object(version, true))?
      let image = link_image(path, true)?
      let all = rows(image)
      let names = [row.name for row in all]
      assert ".gdb_index" in names, names.join(",")
      assert ".debug_gnu_pubnames" not in names
      assert ".debug_gnu_pubtypes" not in names
      let index = named(all, ".gdb_index") ?? all[0]
      assert index.kind == abi.SHT_PROGBITS and index.flags == 0 and index.address == 0
      assert index.align == 4 and index.entry_size == 0
      let data = image[index.offset..index.offset + index.size]
      assert u(data, 0, 4) == 7
      assert u(data, 4, 4) == 24
      assert u(data, 8, 4) == 40
      assert u(data, 12, 4) == 40
      assert u(data, 16, 4) == 60
      assert u(data, 20, 4) == 92
      assert index.size == 120
      let unit_size = if version == 5 { 25 } else { 24 }
      assert u(data, 24, 8) == 0
      assert u(data, 32, 8) == unit_size
      let text = named(all, ".text") ?? all[0]
      assert u(data, 40, 8) == text.address
      assert u(data, 48, 8) == text.address + 8
      assert u(data, 56, 4) == 0
      var found_names: List[Str] = []
      var vectors: List[Int] = []
      for slot in range(4) {
        let name_offset = u(data, 60 + slot * 8, 4)
        let vector_offset = u(data, 60 + slot * 8 + 4, 4)
        if name_offset == 0 {
          assert vector_offset == 0
          continue
        }
        assert name_offset == 16 or name_offset == 22, f"{name_offset}"
        let at = 92 + name_offset
        let end = data.find(b"\0", start: at) ?? -1
        assert end > at
        let raw = data[at..end]
        let name = raw.utf8() ?? "?"
        assert name == "alpha" or name == "Thing", name
        let hash = gdb_hash(raw)
        let step = ((hash * 17).word_and(3)).word_or(1)
        var probe = hash.word_and(3)
        var reachable = false
        for _step in range(4) {
          if probe == slot { reachable = true }
          probe = (probe + step).word_and(3)
        }
        assert reachable
        assert vector_offset == 0 or vector_offset == 8, f"{vector_offset}"
        assert u(data, 92 + vector_offset, 4) == 1
        let value = u(data, 92 + vector_offset + 4, 4)
        if name == "alpha" { assert value == 0 } else { assert value == 268435456 }
        found_names += [name]
        vectors += [vector_offset]
      }
      assert found_names.len() == 2
      assert "alpha" in found_names and "Thing" in found_names
      assert 0 in vectors and 8 in vectors
      let again = link_image(path, true)?
      assert again == image
    }
  }
}

test an_object_without_debug_info_gets_no_index {
  tempdir dir {
    let path = f"{dir}/plain.o"
    fp"{path}".write(plain_object())?
    let image = link_image(path, true)?
    let names = section_names(image)
    assert ".gdb_index" not in names, names.join(",")
    assert ".text" in names
    let stripped = link.build(request.Request(inputs: [request.File(path)], limits: request.Limits(), entry: "main", gdb_index: true, strip: request.StripDebug))?
    assert ".gdb_index" not in section_names(stripped)
  }
}

test separate_debug_file_keeps_the_index_in_the_debug_file {
  tempdir dir {
    let path = f"{dir}/a.o"
    fp"{path}".write(debug_object(4, true))?
    let output = f"{dir}/out"
    let debug = f"{dir}/out.dbg"
    link.link(request.Request(inputs: [request.File(path)], limits: request.Limits(), output: output, entry: "main", gdb_index: true, separate_debug_file: debug))?
    let main_names = section_names(fp"{output}".read_bytes()?)
    let debug_names = section_names(fp"{debug}".read_bytes()?)
    assert ".gdb_index" not in main_names, main_names.join(",")
    assert ".gnu_debuglink" in main_names
    assert ".gdb_index" in debug_names, debug_names.join(",")
  }
}

test damaged_debug_inputs_report_the_donor_text {
  tempdir dir {
    let missing_reloc = f"{dir}/bad.o"
    fp"{missing_reloc}".write(debug_object(4, false))?
    let missing_result = link_image(missing_reloc, true)
    let message = failure_of(missing_result)
    assert message == f"{missing_reloc}: corrupted debug_info_offset", message

    let types = f"{dir}/types.o"
    fp"{types}".write(object_with_section(b".debug_types", b"\x00\x01"))?
    let types_result = link_image(types, true)
    let refused = failure_of(types_result)
    assert "mold's --gdb-index is not compatible with .debug_types" in refused, refused

    let truncated = f"{dir}/short.o"
    fp"{truncated}".write(object_with_section(b".debug_info", b"\x01\x02"))?
    let truncated_result = link_image(truncated, true)
    let broken = failure_of(truncated_result)
    assert broken == "--gdb-index: truncated debug info", broken
  }
}

test the_index_is_absent_without_the_option {
  tempdir dir {
    let path = f"{dir}/a.o"
    fp"{path}".write(debug_object(4, true))?
    let image = link_image(path, false)?
    assert ".gdb_index" not in section_names(image)
  }
}
