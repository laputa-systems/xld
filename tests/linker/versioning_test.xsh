use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.dynamic.versions
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.versioning
use src.version.assign
use src.version.names as names
use src.version.versions as parser

pure script(text: Str) -> assign.Script {
  assign.Script(source: "a.ver", versions: parser.parse("a.ver", text) ?? [])
}

pure defined(name: Str, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))
}

pure unit_of(symbols: List[object.Symbol]) -> object.Object {
  object.Object(name: "a.o", machine: request.Amd64, sections: [], symbols: symbols, first_global: 0, relocations: [])
}

pure sites_of(unit: object.Object) -> Map[plan.Site] {
  var sites: Map[plan.Site] = {}
  for index, symbol in unit.symbols { sites[names.symbol_key(symbol)] = plan.Site(object: 0, symbol: index) }
  sites
}

pure request_for(kind: request.OutputKind, output: Str = "/tmp/libx.so", soname: Str? = null, default_symver: Bool = false) -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), output: output, output_kind: kind, soname: soname, default_symver: default_symver)
}

pure library_symbol(name: Str, version: Str, default_version: Bool, hidden: Bool, version_index: Int) -> elfshared.Symbol {
  elfshared.Symbol(
    name: name, version: version, default_version: default_version, hidden: hidden, value: 0, size: 0,
    kind: 2, bind: 1, visibility: 0, undefined: false, align: 1, writable: false, version_index: version_index,
  )
}

pure library_of(symbols: List[elfshared.Symbol], soname: Str? = null, path: Str = "/x/libfoo.so", searched: Bool = false) -> List[inputs.DynamicInput] {
  let library = elfshared.Library(name: "libfoo.so", soname: soname, needed: [], machine: request.Amd64, symbols: symbols)
  [inputs.DynamicInput(path: path, library: library, searched: searched)]
}

test default_symver_names_a_version_after_the_output_or_soname {
  let unit = unit_of([defined("foo", 0)])
  let setup = versioning.setup([unit], sites_of(unit), [], request.Shared, request_for(request.Shared, default_symver: true), versioning.Config())?
  assert setup.definitions == ["libx.so"]
  assert setup.soname == "libx.so"
  assert setup.exports.len() == 1
  assert setup.exports[0].version == versions.Defined("libx.so", false)
  let named = versioning.setup([unit], sites_of(unit), [], request.Shared, request_for(request.Shared, soname: "libz.so.1", default_symver: true), versioning.Config())?
  assert named.definitions == ["libz.so.1"]
  assert named.exports[0].version == versions.Defined("libz.so.1", false)
}

test a_version_script_versions_exports_and_hides_the_rest {
  let unit = unit_of([defined("foo", 0), defined("bar", 4)])
  let setup = versioning.setup(
    [unit], sites_of(unit), [], request.Shared, request_for(request.Shared),
    versioning.Config(scripts: [script("V1 { global: foo; local: *; };")]),
  )?
  assert setup.definitions == ["V1"]
  assert setup.soname == "libx.so"
  assert [item.name for item in setup.exports] == ["foo"]
  assert setup.exports[0].version == versions.Defined("V1", false)
}

test suffix_names_become_hidden_and_default_versions_and_plain_exports_stay_plain {
  let raw = unit_of([defined("foo@V1", 0), {...defined("foo", 8), suffix: "@@V2"}, defined("bar", 16)])
  let setup = versioning.setup(
    [raw], sites_of(raw), [], request.Shared, request_for(request.Shared),
    versioning.Config(scripts: [script("V1 { }; V2 { };")]),
  )?
  assert setup.definitions == ["V1", "V2"]
  let versions_by_name = [item.version for item in setup.exports]
  assert "foo" == names.base(setup.exports[0].name)
  assert setup.exports[0].version == versions.Defined("V1", true)
  assert setup.exports[1].version == versions.Defined("V2", false)
  assert setup.exports[2].version == versions.Plain
  assert versions_by_name.len() == 3
}

test an_empty_version_suffix_exports_plain_despite_local_star {
  let raw = unit_of([defined("_foo", 0), {...defined("foo", 0), suffix: "@@"}])
  let setup = versioning.setup(
    [raw], sites_of(raw), [], request.Shared, request_for(request.Shared),
    versioning.Config(scripts: [script("{ local: *; };")]),
  )?
  assert setup.definitions == []
  assert [item.name for item in setup.exports] == ["foo"]
  assert setup.exports[0].version == versions.Plain
}

test defining_one_version_hidden_and_default_is_a_duplicate {
  let raw = unit_of([defined("foo@V1", 0), {...defined("foo", 0), suffix: "@@V1"}])
  let result = versioning.setup(
    [raw], sites_of(raw), [], request.Shared, request_for(request.Shared),
    versioning.Config(scripts: [script("V1 { };")]),
  )
  match result {
    Err(failure.LinkError.Report {lines, ..}) => assert lines == ["duplicate symbol: a.o: a.o: foo@V1"]
    else => assert false, "accepted"
  }
}

test imports_bind_to_the_plain_name_default_version_or_the_named_version {
  let libraries = library_of([
    library_symbol("foo", "V1", true, false, 2),
    library_symbol("bar", "V2", false, true, 3),
    library_symbol("baz", "", false, false, 0),
  ], soname: "libfoo.so")
  let plain = versioning.resolve_import("foo", libraries, [])
  assert plain.id == "i:0:0"
  assert plain.name == "foo"
  assert plain.binding == versions.Needed("libfoo.so", "V1", 2)
  let named = versioning.resolve_import("foo@V1", libraries, [])
  assert named.id == plain.id
  assert named.binding == versions.Needed("libfoo.so", "V1", 2)
  let hidden = versioning.resolve_import("bar@V2", libraries, [])
  assert hidden.id == "i:0:1"
  assert hidden.binding == versions.Needed("libfoo.so", "V2", 3)
  let unversioned = versioning.resolve_import("baz", libraries, [])
  assert unversioned.binding == versions.Undef
  assert versioning.resolve_import("foo@V9", libraries, []).binding == versions.Undef
}

test the_needed_name_is_the_soname_or_the_path_or_the_searched_file_name {
  let direct = library_of([], path: "/x/libfoo.so")
  assert versioning.library_name(direct[0]) == "/x/libfoo.so"
  let searched = library_of([], path: "/x/libfoo.so", searched: true)
  assert versioning.library_name(searched[0]) == "libfoo.so"
  let named = library_of([], soname: "libbar.so.1", path: "/x/libfoo.so", searched: true)
  assert versioning.library_name(named[0]) == "libbar.so.1"
}

test excluded_archive_symbols_are_not_exported {
  let raw = object.Object(name: "liba.a(e.o)", machine: request.Amd64, sections: [], symbols: [defined("foo", 0)], first_global: 0, relocations: [])
  var wanted = request_for(request.Shared)
  wanted.exclude_libs = ["ALL"]
  let setup = versioning.setup([raw], sites_of(raw), [], request.Shared, wanted, versioning.Config())?
  assert setup.exports.is_empty()
}
