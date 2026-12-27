use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.separate_debug
use src.io.files
use src.layout.arrange
use src.layout.discard
use src.linker.buildid
use src.resolve.symbols

type Row = {name: Str, kind: Int, flags: Int, address: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}
type Sym = {name: Str, shndx: Int, value: Int}

pure section(name: Str, kind: Int, flags: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 1, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure symbol(name: Str, bind: Int, place: object.Place, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

pure debug_object() -> object.Object {
  object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, b"\x90\x90\x90\x90"),
      section(".debug_info", abi.SHT_PROGBITS, 0, b"\x01\x02\x03\x04\x05\x06\x07\x08"),
      section(".zzz", abi.SHT_PROGBITS, 0, b"\x2a"),
    ], 
    symbols: object.columns_of_symbols([
      symbol("", abi.STB_LOCAL, object.Undefined, 0),
      symbol("main", abi.STB_GLOBAL, object.InSection(1), 0),
      symbol("marker", abi.STB_GLOBAL, object.InSection(3), 0),
    ]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], [], []]), 
  )
}

pure boundary_object() -> object.Object {
  object.Object(
    name: "b.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, b"\x90\x90\x90\x90"),
    ], 
    symbols: object.columns_of_symbols([
      symbol("", abi.STB_LOCAL, object.Undefined, 0),
      symbol("__ehdr_start", abi.STB_GLOBAL, object.ImageStart, 0),
      symbol("_end", abi.STB_GLOBAL, object.ImageEnd, 0),
    ]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
}

pure buildid_object() -> object.Object {
  let note = buildid.part(request.Sha1).sections[0]
  object.Object(
    name: "<linker>", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, b"\x90\x90\x90\x90"),
      note,
    ], 
    symbols: object.columns_of_symbols([]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
}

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
      name: cstr(strings, u(image, at, 4)),
      kind: u(image, at + 4, 4),
      flags: u(image, at + 8, 8),
      address: u(image, at + 16, 8),
      offset: u(image, at + 24, 8),
      size: u(image, at + 32, 8),
      link: u(image, at + 40, 4),
      info: u(image, at + 44, 4),
      align: u(image, at + 48, 8),
      entry_size: u(image, at + 56, 8),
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

pure index_of(all: List[Row], name: Str) -> Int {
  var found = -1
  for index, row in all {
    if row.name == name { found = index }
  }
  found
}

pure symbol_named(image: Bytes, wanted: Str) -> Sym? {
  let all = rows(image)
  let table = named(all, ".symtab")
  if table == null { return null }
  let symtab_row = table ?? all[0]
  let strings = all[symtab_row.link]
  let strings_data = image[strings.offset..strings.offset + strings.size]
  let data = image[symtab_row.offset..symtab_row.offset + symtab_row.size]
  var found: Sym? = null
  for index in range(data.len() / 24) {
    if found != null { continue }
    let at = index * 24
    let name = cstr(strings_data, u(data, at, 4))
    if name == wanted {
      found = Sym(name: name, shndx: u(data, at + 6, 2), value: u(data, at + 8, 8))
    }
  }
  found
}

test debuglink_names_the_debug_file_with_padding_and_checksum {
  assert separate_debug.base_name("/tmp/x/exe.dbg") == "exe.dbg"
  assert separate_debug.base_name("dir/") == "dir"
  assert separate_debug.base_name("exe") == "exe"
  assert separate_debug.base_name("/") == ""
  assert separate_debug.base_name("") == ""
  assert separate_debug.link_size("exe.dbg") == 12
  assert separate_debug.link_size("a") == 8
  assert separate_debug.link_contents("exe.dbg", 1919611808)? == b"exe.dbg\0\xa0\xf3\x6a\x72"
  assert separate_debug.link_size("dex.dbg") == 12
  assert separate_debug.link_contents("dex.dbg", 334776358)? == b"dex.dbg\0\x26\x48\xf4\x13"
  assert separate_debug.link_contents("abc", 16909060)? == b"abc\0\x04\x03\x02\x01"
  assert separate_debug.link_contents("a", 1)? == b"a\0\0\0\x01\0\0\0"
  assert separate_debug.link_contents("", 0)? == b"\0\0\0\0\0\0\0\0"
  assert hash.crc32(b"123456789") == 3421780262
  assert separate_debug.path_of("out", null) == null
  assert separate_debug.path_of("out", "") == "out.dbg"
  assert separate_debug.path_of("out", "x.dbg") == "x.dbg"
}

test split_moves_debug_sections_and_symbols_to_the_debug_file {
  let resolution = symbols.resolve([debug_object()])?
  let layout = arrange.arrange(resolution, request.Amd64, request.Limits())?
  let split = separate_debug.split(resolution, layout, request.Amd64, 0, request.NoId, b"", false, false, "out/exe.dbg")?
  let main_rows = rows(split.main)
  let debug_rows = rows(split.debug)
  let main_names = [row.name for row in main_rows]
  let debug_names = [row.name for row in debug_rows]
  assert ".debug_info" not in main_names, main_names.join(",")
  assert ".gnu_debuglink" in main_names, main_names.join(",")
  assert ".symtab" not in main_names
  assert ".strtab" not in main_names
  assert ".gnu_debuglink" not in debug_names
  assert ".text" in debug_names
  assert ".debug_info" in debug_names
  assert ".symtab" in debug_names
  assert ".strtab" in debug_names
  let link = named(main_rows, ".gnu_debuglink") ?? main_rows[0]
  assert link.kind == abi.SHT_PROGBITS
  assert link.flags == 0
  assert link.align == 4
  assert link.size == 12
  assert link.address == 0
  assert split.main[link.offset..link.offset + link.size] == separate_debug.link_contents("exe.dbg", hash.crc32(split.debug))?
  let text = named(debug_rows, ".text") ?? debug_rows[0]
  assert text.kind == abi.SHT_NOBITS
  assert text.flags == abi.SHF_ALLOC + abi.SHF_EXECINSTR
  assert text.size == 4
  let zzz = named(debug_rows, ".zzz") ?? debug_rows[0]
  assert zzz.kind == abi.SHT_NOBITS
  let info = named(debug_rows, ".debug_info") ?? debug_rows[0]
  assert info.kind == abi.SHT_PROGBITS
  assert info.size == 8
  assert split.debug[info.offset..info.offset + info.size] == b"\x01\x02\x03\x04\x05\x06\x07\x08"
  let marker = symbol_named(split.debug, "marker") ?? Sym(name: "", shndx: -1, value: -1)
  assert marker.name == "marker"
  assert marker.shndx == index_of(debug_rows, ".zzz")
  assert marker.value == 0
  let main_sym = symbol_named(split.debug, "main") ?? Sym(name: "", shndx: -1, value: -1)
  assert main_sym.shndx == index_of(debug_rows, ".text")
  assert u(split.debug, 32, 8) == 0
  assert u(split.debug, 56, 2) == 0
  assert u(split.main, 32, 8) == 64
  assert u(split.main, 56, 2) > 0
  assert u(split.main, 24, 8) == u(split.debug, 24, 8)
}

test boundary_symbols_keep_the_main_files_values_in_the_debug_file {
  let resolution = symbols.resolve([boundary_object()])?
  let layout = arrange.arrange(resolution, request.Amd64, request.Limits())?
  let split = separate_debug.split(resolution, layout, request.Amd64, 0, request.NoId, b"", false, false, "exe.dbg")?
  let ehdr = symbol_named(split.debug, "__ehdr_start") ?? Sym(name: "", shndx: -1, value: -1)
  let end = symbol_named(split.debug, "_end") ?? Sym(name: "", shndx: -1, value: -1)
  assert ehdr.value == arrange.symbol_address(resolution, layout, plan.Site(object: 0, symbol: 1))?
  assert end.value == arrange.symbol_address(resolution, layout, plan.Site(object: 0, symbol: 2))?
  assert ehdr.value != end.value
  assert ehdr.shndx == abi.SHN_ABS
}

test debug_file_shares_the_build_id_and_is_deterministic {
  let resolution = symbols.resolve([buildid_object()])?
  let layout = arrange.arrange(resolution, request.Amd64, request.Limits())?
  let split = separate_debug.split(resolution, layout, request.Amd64, 0, request.Sha1, b"", false, false, "exe.dbg")?
  let main_rows = rows(split.main)
  let debug_rows = rows(split.debug)
  let note = named(main_rows, buildid.SECTION) ?? main_rows[0]
  let debug_note = named(debug_rows, buildid.SECTION) ?? debug_rows[0]
  assert debug_note.kind == abi.SHT_NOTE
  assert debug_note.size == note.size
  let shown = split.main[note.offset..note.offset + note.size]
  assert shown != bytes.zero(note.size)?
  assert split.debug[debug_note.offset..debug_note.offset + debug_note.size] == shown
  let again = separate_debug.split(resolution, layout, request.Amd64, 0, request.Sha1, b"", false, false, "exe.dbg")?
  assert again.main == split.main
  assert again.debug == split.debug
}

test a_debug_path_without_a_file_name_is_refused {
  let resolution = symbols.resolve([debug_object()])?
  let layout = arrange.arrange(resolution, request.Amd64, request.Limits())?
  assert separate_debug.split(resolution, layout, request.Amd64, 0, request.NoId, b"", false, false, "/") is Err(_)
  assert separate_debug.split(resolution, layout, request.Amd64, 0, request.NoId, b"", false, false, "") is Err(_)
}

test strip_all_leaves_the_debug_file_without_symbols_or_debug_sections {
  let resolution = symbols.resolve(discard.strip_debug([debug_object()]))?
  let layout = arrange.arrange(resolution, request.Amd64, request.Limits())?
  let split = separate_debug.split(resolution, layout, request.Amd64, 0, request.NoId, b"", false, true, "exe.dbg")?
  let main_names = [row.name for row in rows(split.main)]
  let debug_names = [row.name for row in rows(split.debug)]
  assert ".gnu_debuglink" in main_names, main_names.join(",")
  assert ".symtab" not in main_names
  assert ".symtab" not in debug_names, debug_names.join(",")
  assert ".strtab" not in debug_names
  assert ".debug_info" not in debug_names
  assert ".zzz" in debug_names
}

test both_outputs_are_staged_before_either_target_is_replaced {
  tempdir dir {
    let main = dir / "out"
    main.write(b"old")?
    let missing = dir / "missing/debug.dbg"
    assert files.publish_pair(f"{main}", b"new", 0o644, f"{missing}", b"dbg", 0o644) is Err(_)
    assert main.read_bytes()? == b"old"
    assert !missing.exists()?
    assert files.publish_pair(f"{main}", b"new", 0o755, f"{dir}/out.dbg", b"dbg", 0o644) is Ok(_)
    assert main.read_bytes()? == b"new"
    assert fp"{dir}/out.dbg".read_bytes()? == b"dbg"
  }
}
