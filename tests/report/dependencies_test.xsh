use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.shared as shared
use src.io.inputs
use src.report.dependencies

pure section(name: Str, kind: Int, flags: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure symbol(name: Str, place: object.Place, bind: Int = abi.STB_GLOBAL) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

pure reloc(kind: Int, index: Int) -> object.Relocation {
  object.Relocation(offset: 0, kind: kind, symbol: index, addend: 0)
}

# a.o refers to shared_value in b.o's .data, add in b.o's .text, and archive_fn in the archive member libx.a(c.o).
# It repeats shared_value and gives one reference to a local symbol, one to its own definition and R_NONE, which
# report nothing.
pure fixture() -> plan.Resolution {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let data = section(".data", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE)
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([
      symbol("", object.Undefined), symbol("local", object.Undefined), symbol("global_a", object.InSection(1)),
      symbol("shared_value", object.Undefined), symbol("add", object.Undefined), symbol("archive_fn", object.Undefined),
    ]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [reloc(1, 2), reloc(1, 3), reloc(0, 3), reloc(1, 3), reloc(1, 1), reloc(1, 4), reloc(1, 5)]]), 
  )
  let b = object.Object(
    name: "dir/../b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text, data], 
    symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("add", object.InSection(1)), symbol("shared_value", object.InSection(2))]), 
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
    },
  )
}

test print_dependencies_has_the_donor_header_and_one_line_per_referenced_definition {
  let lines = dependencies.lines(fixture())
  assert lines[0] == "# This is an output of the mold linker's --print-dependencies option."
  assert lines[1] == "#"
  assert lines[4] == "# on <section2> to use <symbol>. <symbol-type> is either \"u\" or \"w\" for"
  assert lines[5] == "# regular undefined or weak undefined, respectively."
  assert lines[8] == "# compile source files with the -ffunction-sections compiler flag."
  assert lines[9] == ""
  assert lines[10] == "a.o:(.text)\tb.o:(.data)\tu\tshared_value"
  assert lines[11] == "a.o:(.text)\tb.o:(.text)\tu\tadd"
  assert lines[12] == "a.o:(.text)\tlibx.a(c.o):(.text)\tu\tarchive_fn"
  assert lines.len() == 13
}

test a_weak_reference_is_marked_w {
  let resolution = fixture()
  let unit = resolution.objects[0]
  let symbols = object.update_symbols(unit.symbols, [object.SymbolEdit(index: 4, entry: symbol("weak_only", object.Undefined, abi.STB_WEAK))])
  let reference = {...unit, symbols: symbols, relocations: [object.empty_relocations(), object.columns_of_relocations([reloc(1, 4)])]}
  let b = resolution.objects[1]
  let b_symbols = object.update_symbols(b.symbols, [object.SymbolEdit(index: 2, entry: symbol("weak_only", object.InSection(2), abi.STB_WEAK))])
  let target = {...b, symbols: b_symbols}
  let lines = dependencies.lines({
    ...resolution,
    objects: [reference, target, resolution.objects[2]],
    sites: {weak_only: plan.Site(object: 1, symbol: 2), archive_fn: plan.Site(object: 2, symbol: 1)},
  })
  assert lines.len() == 11
  assert lines[10] == "a.o:(.text)\tb.o:(.data)\tw\tweak_only"
}

test a_definition_without_a_section_is_named_by_its_file {
  let resolution = fixture()
  let unit = resolution.objects[0]
  let symbols = object.columns_of_symbols([symbol("", object.Undefined), symbol("archive_fn", object.InSection(1))])
  let c = {...resolution.objects[2], symbols: symbols}
  let b = {...resolution.objects[1], symbols: object.columns_of_symbols([symbol("", object.Undefined), symbol("add", object.InSection(1)), symbol("shared_value", object.Absolute)])}
  let lines = dependencies.lines({...resolution, objects: [unit, b, c]})
  assert lines[10] == "a.o:(.text)\tb.o\tu\tshared_value"
}

test dependency_file_lists_files_sorted_once_after_cleaning {
  let lines = dependencies.dependency_file("out/x", ["b.o", "./a.o", "libx.a", "a.o", "dir/../b.o", "libx.a(c.o)"])
  assert lines == ["out/x: a.o b.o libx.a libx.a(c.o)", "", "a.o:", "", "b.o:", "", "libx.a:", "", "libx.a(c.o):"]
}

pure shared_symbol(name: Str, undefined: Bool, bind: Int = abi.STB_GLOBAL) -> shared.Symbol {
  shared.Symbol(name: name, version: "", version_index: 0, default_version: false, hidden: false, value: 0, size: 0, kind: 0, bind: bind, visibility: 0, undefined: undefined, align: 1, writable: false)
}

pure shared_input(path: Str, symbols: List[shared.Symbol]) -> inputs.DynamicInput {
  inputs.DynamicInput(
    path: path,
    library: shared.Library(name: path, soname: null, needed: [], audit: "", machine: request.Amd64, symbols: symbols),
    searched: false, as_needed: false, order: 0,
  )
}

test imports_name_their_library_and_shared_references_are_reported {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("start", object.InSection(1)), symbol("imported", object.Undefined)]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[], [reloc(1, 1)]]), 
  )
  let b = object.Object(
    name: "b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("add", object.InSection(1))]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let linker = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0), section(".plt", abi.SHT_PROGBITS, abi.SHF_ALLOC)], 
    symbols: object.columns_of_symbols([symbol("imported", object.InSection(1))]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(
    objects: [a, b, linker],
    sites: {imported: plan.Site(object: 2, symbol: 0), add: plan.Site(object: 1, symbol: 0)},
  )
  let library = shared_input("dir/../lib.so", [shared_symbol("imported", false), shared_symbol("add", true)])
  let lines = dependencies.lines(resolution, [library])
  assert lines[10] == "a.o:(.text)\tlib.so\tu\timported"
  assert lines[11] == "lib.so\tb.o:(.text)\tu\tadd"
  assert lines.len() == 12
}

test a_shared_unresolved_reference_names_the_object_that_also_refers_to_it {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR)
  let a = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0), text], 
    symbols: object.columns_of_symbols([symbol("start", object.InSection(1)), symbol("weak_missing", object.Undefined, abi.STB_WEAK)]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [a], sites: {})
  let library = shared_input("lib.so", [shared_symbol("weak_missing", true, abi.STB_WEAK)])
  let lines = dependencies.lines(resolution, [library])
  assert lines[10] == "lib.so\ta.o\tw\tweak_missing"
  assert lines.len() == 11
}
