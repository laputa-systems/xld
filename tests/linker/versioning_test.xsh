use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.versioning
use src.resolve.symbols
use src.version.assign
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
  object.Object(name: "a.o", machine: request.Amd64, sections: [none, code], symbols: built, first_global: 0, relocations: [[], []])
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
