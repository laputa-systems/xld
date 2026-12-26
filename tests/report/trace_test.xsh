use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.shared as shared
use src.io.inputs
use src.report.trace as report
use src.resolve.select as selection
use tests.archive.build as ar

pure section(name: Str, kind: Int, flags: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure symbol(name: Str, place: object.Place, bind: Int = abi.STB_GLOBAL) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

# A minimal relocatable object: the ELF magic and e_type ET_REL, which is all --trace reads.
pure object_bytes() -> Bytes {
  bytes.concat([b"\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00", b"\x01\x00", b"\x00\x00\x00\x00"])
}

test trace_names_every_object_and_archive_member_in_order {
  let regular = selection.Source(name: "dir/lib.a", data: ar.whole([ar.member("c.o/", object_bytes()), ar.member("note", b"hello")]))
  let thin = selection.Source(name: "dir/t.a", data: ar.thin([ar.header("x.o/", "22")]), external: {"x.o": object_bytes()})
  let plain = selection.Source(name: "dir/../a.o", data: object_bytes())
  let lines = match report.file_lines([plain, regular, thin]) {
    Ok(found) => found
    Err(_) => []
  }
  assert lines == ["trace: a.o", "trace: dir/lib.a(c.o)", "trace: dir/t.a(dir/x.o)"]
}

# a.o (a root) refers to shared_value and add in b.o (a root) and archive_fn in libx.a(c.o), which it keeps. A weak
# reference in a.o pulls nothing.
pure fixture() -> plan.Resolution {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let data = section(".data", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE)
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([
      symbol("", object.Undefined), symbol("local", object.Undefined), symbol("global_a", object.InSection(1)),
      symbol("shared_value", object.Undefined), symbol("add", object.Undefined), symbol("archive_fn", object.Undefined),
      symbol("weak_ref", object.Undefined, abi.STB_WEAK),
    ]), 
    first_global: 2,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let b = object.Object(
    name: "dir/../b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text, data], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("add", object.InSection(1)), symbol("shared_value", object.InSection(2)), symbol("weak_ref", object.InSection(1))]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let c = object.Object(
    name: "libx.a(c.o)",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("archive_fn", object.InSection(1))]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  plan.Resolution(
    objects: [a, b, c],
    sites: {
      global_a: plan.Site(object: 0, symbol: 2),
      add: plan.Site(object: 1, symbol: 1),
      shared_value: plan.Site(object: 1, symbol: 2),
      archive_fn: plan.Site(object: 2, symbol: 1),
      weak_ref: plan.Site(object: 1, symbol: 3),
    },
  )
}

test trace_symbol_reports_definitions_references_and_keeps_in_walk_order {
  let traced = ["add", "shared_value", "archive_fn", "weak_ref", "missing"]
  let lines = report.symbol_lines(fixture().objects, [true, true, false], traced, [])
  let expected = [
    "trace-symbol: a.o: reference to shared_value",
    "trace-symbol: a.o: reference to add",
    "trace-symbol: a.o: reference to archive_fn",
    "trace-symbol: a.o keeps libx.a(c.o) for archive_fn",
    "trace-symbol: a.o: weak reference to weak_ref",
    "trace-symbol: libx.a(c.o): definition of archive_fn",
    "trace-symbol: b.o: definition of add",
    "trace-symbol: b.o: definition of shared_value",
    "trace-symbol: b.o: definition of weak_ref",
  ]
  assert lines == expected
}

test trace_symbol_tolerates_a_duplicate_definition_and_keeps_the_first_strong_one {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let first = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("weak", object.InSection(1), abi.STB_WEAK), symbol("strong", object.InSection(1))]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let second = object.Object(
    name: "b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("weak", object.InSection(1)), symbol("strong", object.InSection(1))]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let lines = report.symbol_lines([first, second], [true, true], ["weak", "strong"], [])
  assert lines == [
    "trace-symbol: a.o: definition of weak",
    "trace-symbol: a.o: definition of strong",
    "trace-symbol: b.o: definition of weak",
    "trace-symbol: b.o: definition of strong",
  ]
}

test trace_symbol_reports_the_first_reference_to_an_unresolved_name {
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC)], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("local", object.Undefined), symbol("missing", object.Undefined), symbol("weak_missing", object.Undefined, abi.STB_WEAK)]), 
    first_global: 2,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let b = object.Object(
    name: "b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC)], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("missing", object.Undefined), symbol("weak_missing", object.Undefined, abi.STB_WEAK)]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [a, b], sites: {})
  assert report.unresolved_lines(resolution, ["missing", "weak_missing", "never_mentioned"]) == [
    "trace-symbol: a.o: unresolved symbol missing",
    "trace-symbol: a.o: unresolved weak symbol weak_missing",
  ]
}

pure shared_symbol(name: Str, undefined: Bool, bind: Int = abi.STB_GLOBAL) -> shared.Symbol {
  shared.Symbol(name: name, version: "", version_index: 0, default_version: false, hidden: false, value: 0, size: 0, kind: 0, bind: bind, visibility: 0, undefined: undefined, align: 1, writable: false)
}

pure shared_input(path: Str, order: Int, as_needed: Bool, symbols: List[shared.Symbol]) -> inputs.DynamicInput {
  inputs.DynamicInput(
    path: path,
    library: shared.Library(name: path, soname: null, needed: [], audit: "", machine: request.Amd64, symbols: symbols),
    searched: false, as_needed: as_needed, order: order,
  )
}

test trace_lists_shared_libraries_in_command_line_order {
  let first = selection.Source(name: "a.o", data: object_bytes(), order: 0)
  let second = selection.Source(name: "b.o", data: object_bytes(), order: 2)
  let library = shared_input("dir/../c.so", 1, false, [])
  let lines = match report.file_lines([first, second], [library]) {
    Ok(found) => found
    Err(_) => []
  }
  assert lines == ["trace: a.o", "trace: c.so", "trace: b.o"]
}

test trace_symbol_reports_shared_library_definitions_and_keeps {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("baz", object.Undefined)]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let library = shared_input("dir/../c.so", 1, true, [shared_symbol("baz", false)])
  let lines = report.symbol_lines([a], [true], ["baz"], [], [library])
  assert lines == [
    "trace-symbol: a.o: reference to baz",
    "trace-symbol: a.o keeps c.so for baz",
    "trace-symbol: c.so: definition of baz",
  ]
}
