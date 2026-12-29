use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.contracts.failure
use src.dynamic.versions as vtable
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.versioning
use src.resolve.symbols
use src.version.assign
use src.version.names
use src.version.versions

pure script(text: Str) -> versioning.Sources {
  versioning.Sources(scripts: [assign.Script(source: "a.ver", versions: versions.parse("a.ver", text) ?? [])], lists: [])
}

pure listing(text: Str) -> versioning.Sources {
  versioning.Sources(scripts: [], lists: [assign.Listing(source: "a.list", patterns: versions.parse_dynamic_list("a.list", text) ?? [])])
}

pure object_with(symbols: List[Str], visibility: Int = 0) -> object.Object {
  let none = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let code = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 1, entry_size: 0, size: 1, link: 0, info: 0, data: b"\x90")
  let built = [object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: visibility, place: object.InSection(1)) for name in symbols]
  object.Object(name: "a.o",  machine: request.Amd64,  sections: [none, code],  symbols: object.columns_of_symbols(built),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]))
}

pure library_symbol(name: Str) -> elfshared.Symbol {
  elfshared.Symbol(name: name, version: "", default_version: false, hidden: false, value: 0, size: 0, kind: 2, bind: 1, visibility: 0, undefined: false, align: 1, writable: false)
}

pure library(symbols: List[Str]) -> inputs.DynamicInput {
  inputs.DynamicInput(path: "libx.so", library: elfshared.Library(name: "libx.so", soname: "libx.so", needed: [], machine: request.Amd64, symbols: [library_symbol(name) for name in symbols]))
}

pure ask(kind: request.OutputKind, default_symver: Bool = false, undefined_version: Bool = false) -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), output: "out/c.so", output_kind: kind, default_symver: default_symver, undefined_version: undefined_version)
}

pure applied(unit: object.Object, libs: List[inputs.DynamicInput], wanted: request.Request, sources: versioning.Sources) -> versioning.Applied {
  let sites = symbols.resolve([unit], imports: {}).sites
  versioning.apply([unit], sites, libs, wanted, sources) ?? versioning.Applied(definitions: [], exported: {}, version: {}, hidden: {}, localized: {}, listed: {}, warnings: [])
}

test a_script_versions_exports_and_localizes_a_shared_library {
  let unit = object_with(["foo", "bar"])
  let done = applied(unit, [], ask(request.Shared), script("VER1 { global: foo; local: *; };"))
  assert done.definitions == ["VER1"]
  assert done.exported.get("foo") ?? false
  assert !(done.exported.get("bar") ?? true)
  assert (done.version.get("foo") ?? "") == "VER1"
  assert (done.version.get("bar") ?? null) == null
  assert done.localized.get("bar") ?? false
  assert !(done.localized.get("foo") ?? false)
}

test an_executable_exports_symbols_a_shared_library_mentions {
  let unit = object_with(["foo", "bar"])
  let done = applied(unit, [library(["foo"])], ask(request.Pie), script(""))
  assert done.exported.get("foo") ?? false
  assert !(done.exported.get("bar") ?? true)
  assert (done.version.get("foo") ?? null) == null
  assert done.localized.is_empty()
}

test a_static_output_exports_nothing_without_dynamic_options {
  let unit = object_with(["foo", "bar"])
  let empty = versioning.Sources(scripts: [], lists: [])
  assert applied(unit, [], ask(request.Static), empty).exported.is_empty()
  assert applied(unit, [], ask(request.StaticPie), empty).exported.is_empty()
  let dynamic = applied(unit, [], {...ask(request.Static), export_dynamic: true}, empty)
  assert dynamic.exported.get("foo") ?? false
  assert dynamic.exported.get("bar") ?? false
  let pie = applied(unit, [], ask(request.Pie), empty)
  assert !(pie.exported.get("foo") ?? true)
}

test a_hidden_definition_is_never_exported {
  let unit = object_with(["foo"], visibility: 2)
  let done = applied(unit, [], ask(request.Shared), script("VER1 { global: *; };"))
  assert !(done.exported.get("foo") ?? true)
  assert (done.version.get("foo") ?? null) == null
}

test a_dynamic_list_exports_its_matches_in_an_executable_even_when_local {
  let unit = object_with(["foo", "bar"])
  let done = applied(unit, [], ask(request.Pie), listing("{ foo; };"))
  assert done.exported.get("foo") ?? false
  assert !(done.exported.get("bar") ?? true)
  let both = versioning.Sources(
    scripts: [assign.Script(source: "a.ver", versions: versions.parse("a.ver", "{ local: *; };") ?? [])],
    lists: [assign.Listing(source: "a.list", patterns: versions.parse_dynamic_list("a.list", "{ foo; };") ?? [])],
  )
  let overridden = applied(unit, [], ask(request.Pie), both)
  assert overridden.exported.get("foo") ?? false
  assert overridden.localized.get("foo") ?? false
}

test default_symver_names_the_first_definition_after_the_soname_fallback {
  let unit = object_with(["foo"])
  let done = applied(unit, [], ask(request.Shared, default_symver: true), script(""))
  assert done.definitions == ["c.so"]
  assert (done.version.get("foo") ?? "") == "c.so"
  assert done.exported.get("foo") ?? false
}

test an_exact_name_nothing_defines_warns_unless_undefined_version {
  let unit = object_with(["main"])
  let wanted = ask(request.Pie)
  let warned = applied(unit, [], wanted, script("ver_x { global: missing; };"))
  assert warned.warnings == ["a.ver: cannot assign version `ver_x` to symbol `missing`: symbol not found"]
  let quiet = applied(unit, [], ask(request.Pie, undefined_version: true), script("ver_x { global: missing; };"))
  assert quiet.warnings.is_empty()
}

test a_name_a_shared_library_defines_is_not_reported {
  let unit = object_with(["main"])
  let done = applied(unit, [library(["foo"])], ask(request.Shared), script("ver_x { global: foo; };"))
  assert done.warnings.is_empty()
}

test a_default_version_suffix_is_decided_under_its_base_name {
  let unit = names.normalize(object_with(["foo@VER1", "foo@@VER2"]))
  let done = applied(unit, [], ask(request.Shared), script("VER1 { }; VER2 { };"))
  assert (done.version.get("foo@VER1") ?? "") == "VER1"
  assert done.hidden.get("foo@VER1") ?? false
  assert done.exported.get("foo@VER1") ?? false
  assert (done.version.get("foo") ?? "") == "VER2"
  assert !(done.hidden.get("foo") ?? true)
  assert done.exported.get("foo") ?? false
}

test an_empty_default_version_suffix_is_exported_plain_against_local_star {
  let unit = names.normalize(object_with(["_foo", "foo@@"]))
  let done = applied(unit, [], ask(request.Shared), script("{ local: *; };"))
  assert done.exported.get("foo") ?? false
  assert (done.version.get("foo") ?? null) == null
}

test the_same_version_as_both_hidden_and_default_is_a_duplicate {
  let unit = names.normalize(object_with(["foo@VER1", "foo@@VER1"]))
  let sites = symbols.resolve([unit], imports: {}).sites
  let result = versioning.apply([unit], sites, [], ask(request.Shared), script("VER1 { };"))
  match result {
    Err(failure.LinkError.Report {lines, ..}) => assert lines == ["duplicate symbol: a.o: a.o: foo@VER1"]
    Ok(_) => assert false, "accepted"
    Err(_) => assert false, "other failure"
  }
}

test different_versions_of_one_symbol_are_not_a_duplicate {
  let unit = names.normalize(object_with(["foo@VER1", "foo@@VER2"]))
  let sites = symbols.resolve([unit], imports: {}).sites
  let result = versioning.apply([unit], sites, [], ask(request.Shared), script("VER1 { }; VER2 { };"))
  assert result is Ok(_)
}

test an_import_binds_to_the_version_it_names {
  let defaulted = elfshared.Symbol(
    name: "foo", version: "V2", version_index: 3, default_version: true, hidden: false, value: 0, size: 0,
    kind: 2, bind: 1, visibility: 0, undefined: false, align: 1, writable: false,
  )
  let hidden = elfshared.Symbol(
    name: "bar", version: "V1", version_index: 2, default_version: false, hidden: true, value: 0, size: 0,
    kind: 2, bind: 1, visibility: 0, undefined: false, align: 1, writable: false,
  )
  let lib = inputs.DynamicInput(path: "/x/libfoo.so", library: elfshared.Library(
    name: "libfoo.so", soname: "libfoo.so", needed: [], machine: request.Amd64, symbols: [defaulted, hidden],
  ), searched: false)
  let plain = versioning.resolve_import("foo", [lib], [])
  assert plain.name == "foo"
  assert plain.id == "i:0:0"
  assert plain.binding == vtable.Needed("libfoo.so", "V2", 3)
  let named = versioning.resolve_import("foo@V2", [lib], [])
  assert named.id == plain.id
  assert named.binding == vtable.Needed("libfoo.so", "V2", 3)
  let only_hidden = versioning.resolve_import("bar@V1", [lib], [])
  assert only_hidden.id == "i:0:1"
  assert only_hidden.binding == vtable.Needed("libfoo.so", "V1", 2)
  let unresolved = versioning.resolve_import("bar", [lib], [])
  assert unresolved.id == "u:bar"
  assert unresolved.binding == vtable.Undef
}

test a_searched_library_is_named_by_its_file_name_without_a_soname {
  let none = elfshared.Library(name: "libfoo.so", soname: null, needed: [], machine: request.Amd64, symbols: [])
  let searched = inputs.DynamicInput(path: "/x/y/libfoo.so", library: none, searched: true)
  assert versioning.library_name(searched) == "libfoo.so"
  let direct = inputs.DynamicInput(path: "/x/y/libfoo.so", library: none, searched: false)
  assert versioning.library_name(direct) == "/x/y/libfoo.so"
}

test a_strong_object_reference_makes_an_import_global_over_a_weak_library_symbol {
  let weak = elfshared.Symbol(
    name: "foo", version: "V1", version_index: 2, default_version: true, hidden: false, value: 0, size: 0,
    kind: 2, bind: 2, visibility: 0, undefined: false, align: 1, writable: false,
  )
  let lib = inputs.DynamicInput(path: "libfoo.so", library: elfshared.Library(
    name: "libfoo.so", soname: "libfoo.so", needed: [], machine: request.Amd64, symbols: [weak],
  ))
  let reference = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [], 
    symbols: object.columns_of_symbols([object.Symbol(name: "foo", value: 0, size: 0, bind: 1, kind: 2, visibility: 0, place: object.Undefined)]), 
    first_global: 0,  relocations: [], 
  )
  let strong = versioning.resolve_import("foo", [lib], [reference])
  assert strong.bind == 1
  let weak_ref = object.Object(
    name: "b.o",  machine: request.Amd64,  sections: [], 
    symbols: object.columns_of_symbols([object.Symbol(name: "foo", value: 0, size: 0, bind: 2, kind: 2, visibility: 0, place: object.Undefined)]), 
    first_global: 0,  relocations: [], 
  )
  assert versioning.resolve_import("foo", [lib], [weak_ref]).bind == 2
}
