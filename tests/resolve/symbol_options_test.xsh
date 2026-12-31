use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.resolve.gc
use src.resolve.select as selection
use src.resolve.symbols
use src.resolve.unresolved
use tests.archive.build as ar
use tests.elf.build

const LIMITS = request.Limits()
const CODE = 6
const DATA = 3
const R_64 = 1
const TEXT = abi.SHF_ALLOC + abi.SHF_EXECINSTR

pure symbol(name: Str, bind: Int, kind: Int, visibility: Int, place: object.Place, value: Int, size: Int = 0) -> object.Symbol {
  object.Symbol(name: name, value: value, size: size, bind: bind, kind: kind, visibility: visibility, place: place)
}

pure global(name: Str, place: object.Place, value: Int = 0) -> object.Symbol {
  symbol(name, abi.STB_GLOBAL, 0, 0, place, value)
}

pure weak(name: Str, place: object.Place) -> object.Symbol {
  symbol(name, abi.STB_WEAK, 0, 0, place, 0)
}

pure section(name: Str, kind: Int, flags: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size)? }
  object.Section(name: name, kind: kind, flags: flags, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure code(name: Str, size: Int = 16) -> object.Section {
  section(name, abi.SHT_PROGBITS, CODE, size)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure null_symbol() -> object.Symbol {
  symbol("", abi.STB_LOCAL, 0, 0, object.Undefined, 0)
}

pure unit(name: Str, sections: List[object.Section], public: List[object.Symbol], relocations: List[List[object.Relocation]] = []) -> object.Object {
  let locals = [null_symbol()]
  let entries = if relocations.is_empty() { [[] for _ in sections] } else { relocations }
  object.Object(name: name,  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols(locals + public),  first_global: locals.len(),  relocations: object.columns_of_relocation_sections(entries))
}

pure reloc(offset: Int, symbol: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: R_64, symbol: symbol, addend: 0)
}

pure plain_request() -> request.Request {
  request.Request(inputs: [], limits: LIMITS, entry: "_start")
}

# ---- symbol resolution ----

test duplicate_symbols_use_the_donor_text_and_arrive_in_one_failure {
  let first = unit("a.o", [null_section(), code(".text")], [global("main", object.InSection(1))])
  let second = unit("b.o", [null_section(), code(".text")], [global("main", object.InSection(1)), global("other", object.InSection(1))])
  let third = unit("c.o", [null_section(), code(".text")], [global("main", object.InSection(1)), global("other", object.InSection(1))])
  match symbols.resolve([first, second, third]) {
    Ok(_) => assert false, "duplicate symbols resolved"
    Err(failure.LinkError.Report {lines: lines, ..}) => {
      assert [line for line in lines] == [
        "duplicate symbol: b.o: a.o: main",
        "duplicate symbol: c.o: a.o: main",
        "duplicate symbol: c.o: b.o: other",
      ], lines.join(" | ")
    }
    Err(problem) => assert false, problem.message
  }
}

test duplicate_symbols_skip_weak_and_common_and_allow_multiple_keeps_the_first {
  let first = unit("a.o", [null_section(), code(".text")], [
    weak("w", object.InSection(1)),
    global("c", object.Common),
  ])
  let second = unit("b.o", [null_section(), code(".text")], [
    global("w", object.InSection(1)),
    global("c", object.InSection(1)),
  ])
  let resolution = symbols.resolve([first, second])?
  assert resolution.sites["w"] == plan.Site(object: 1, symbol: 1)
  assert resolution.sites["c"] == plan.Site(object: 1, symbol: 2)
  let one = unit("a.o", [null_section(), code(".text")], [global("main", object.InSection(1))])
  let two = unit("b.o", [null_section(), code(".text")], [global("main", object.InSection(1))])
  let allowed = symbols.resolve([one, two], allow_multiple: true)?
  assert allowed.sites["main"] == plan.Site(object: 0, symbol: 1)
  assert symbols.duplicates([one, two]) == ["duplicate symbol: b.o: a.o: main"]
  assert symbols.duplicates([]).is_empty()
}

pure no_site(result: Result[plan.Site?, failure.LinkError]) -> Bool {
  match result {
    Ok(site) => site == null
    Err(_) => false
  }
}

test an_undefined_symbol_resolves_to_null_only_when_allowed {
  let first = unit("a.o", [null_section(), code(".text")], [global("_start", object.InSection(1)), global("missing", object.Undefined)])
  let resolution = symbols.resolve([first])?
  assert symbols.definition(resolution, 0, 2) is Err(_)
  let allowed = {...resolution, allow_undefined: true}
  assert no_site(symbols.definition(allowed, 0, 2))
  let weak_unit = unit("b.o", [null_section(), code(".text")], [weak("maybe", object.Undefined)])
  assert no_site(symbols.definition(symbols.resolve([weak_unit])?, 0, 1))
}

# ---- policy ----

test the_missing_policy_follows_the_request {
  assert unresolved.policy(plain_request()) is unresolved.MissingError
  assert unresolved.policy({...plain_request(), report_undefined: false}) is unresolved.MissingIgnore
  assert unresolved.policy({...plain_request(), report_undefined: true, error_unresolved: false}) is unresolved.MissingWarn
  assert unresolved.policy({...plain_request(), report_undefined: false, error_unresolved: false}) is unresolved.MissingIgnore
}

# ---- require-defined ----

test require_defined_reports_every_missing_name_unless_noinhibit_exec {
  let wanted = {...plain_request(), require_defined: ["one", "two"]}
  let finding = unresolved.require_defined({}, wanted)
  assert finding.errors == ["--require-defined: undefined symbol: one", "--require-defined: undefined symbol: two"]
  assert finding.warnings.is_empty()
  let relaxed = {...wanted, noinhibit_exec: true}
  let soft = unresolved.require_defined({}, relaxed)
  assert soft.errors.is_empty()
  assert soft.warnings == finding.errors
  let satisfied = unresolved.require_defined({one: plan.Site(object: 0, symbol: 0), two: plan.Site(object: 0, symbol: 0)}, wanted)
  assert satisfied.errors.is_empty() and satisfied.warnings.is_empty()
}

# ---- undefined reference diagnostics ----

# One object with `<stdin>` as its source name, a local function `main` in .text, and one undefined reference.
pure source_unit(name: Str, with_source: Bool) -> object.Object {
  var locals = [null_symbol()]
  if with_source { locals += [symbol("<stdin>", abi.STB_LOCAL, 4, 0, object.Absolute, 0)] }
  locals += [symbol("main", abi.STB_LOCAL, 2, 0, object.InSection(1), 0, 16)]
  let globals = [symbol("missing", abi.STB_GLOBAL, 0, 0, object.Undefined, 0)]
  object.Object(
    name: name,  machine: request.Amd64, 
    sections: [null_section(), code(".text", 16)], 
    symbols: object.columns_of_symbols(locals + globals),  first_global: locals.len(), 
    relocations: object.columns_of_relocation_sections([[], [reloc(4, locals.len())]]), 
  )
}

test an_undefined_reference_uses_the_donor_text_with_source_and_function {
  let unit = source_unit("a.o", true)
  let resolution = symbols.resolve([unit])?
  let finding = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert finding.errors == [
    "undefined symbol: missing\n>>> referenced by <stdin>\n>>>               a.o:(main)",
  ], finding.errors.join(" | ")
  assert finding.warnings.is_empty()
}

test a_reference_without_a_source_name_names_the_section {
  let unit = source_unit("b.o", false)
  let resolution = symbols.resolve([unit])?
  let finding = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert finding.errors == [
    "undefined symbol: missing\n>>> referenced by b.o:(.text)\n>>>               b.o:(main)",
  ], finding.errors.join(" | ")
}

test references_are_collected_in_input_order_three_shown_then_counted {
  let first = source_unit("a.o", true)
  let second = source_unit("b.o", false)
  let third = source_unit("c.o", true)
  let fourth = source_unit("d.o", true)
  let resolution = symbols.resolve([first, second, third, fourth])?
  let finding = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert finding.errors.len() == 1
  let lines = finding.errors[0].split("\n")
  assert lines[0] == "undefined symbol: missing"
  assert lines[1] == ">>> referenced by <stdin>"
  assert lines[2] == ">>>               a.o:(main)"
  assert lines[3] == ">>> referenced by b.o:(.text)"
  assert lines[4] == ">>>               b.o:(main)"
  assert lines[5] == ">>> referenced by <stdin>"
  assert lines[6] == ">>>               c.o:(main)"
  assert lines[7] == ">>> referenced 1 more times"
}

test weak_and_defined_references_are_not_reported {
  let first = unit("a.o", [null_section(), code(".text")], [
    global("main", object.InSection(1)),
    weak("maybe", object.Undefined),
    global("present", object.Undefined),
  ], [[], [reloc(0, 2), reloc(8, 3)]])
  let second = unit("b.o", [null_section(), code(".text")], [global("present", object.InSection(1))], [[], []])
  let resolution = symbols.resolve([first, second])?
  let finding = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert finding.errors.is_empty() and finding.warnings.is_empty()
}

test a_relaxed_local_dynamic_sequence_does_not_report_its_tls_get_addr_call {
  # lea 0(%rip), %rdi ; R_X86_64_TLSLD at 3, call __tls_get_addr ; R_X86_64_PLT32 at 8
  let lea_call = bytes.from_ints([72, 141, 61, 0, 0, 0, 0, 232, 0, 0, 0, 0]) ?? b""
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: TEXT, align: 16, entry_size: 0, size: 12, link: 0, info: 0, data: lea_call)
  let api = symbol("__tls_get_addr", abi.STB_GLOBAL, 0, 0, object.Undefined, 0)
  let relocations = [
    object.Relocation(offset: 3, kind: 20, symbol: 0, addend: 0),
    object.Relocation(offset: 8, kind: 4, symbol: 1, addend: -4),
  ]
  let obj = object.Object(name: "tls.o", machine: request.Amd64, sections: [null_section(), text],
    symbols: object.columns_of_symbols([null_symbol(), api]), first_global: 1,
    relocations: object.columns_of_relocation_sections([[], relocations]))
  let resolution = symbols.resolve([obj])?
  let static_link = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert static_link.errors.is_empty(), static_link.errors.join(" | ")
  # A shared output keeps the call, so the reference is reported there.
  let shared = unresolved.references(resolution, {...plain_request(), output_kind: request.Shared}, unresolved.MissingError)
  assert shared.errors.len() == 1
  assert shared.errors[0].starts_with("undefined symbol: __tls_get_addr")
}

test ignore_skips_non_hidden_unresolved_symbols_but_warn_reports_them {
  let unit = source_unit("a.o", true)
  let resolution = symbols.resolve([unit])?
  let ignored = unresolved.references(resolution, {...plain_request(), report_undefined: false}, unresolved.MissingIgnore)
  assert ignored.errors.is_empty() and ignored.warnings.is_empty()
  let warned = unresolved.references(resolution, {...plain_request(), error_unresolved: false}, unresolved.MissingWarn)
  assert warned.errors.is_empty()
  assert warned.warnings == ["undefined symbol: missing\n>>> referenced by <stdin>\n>>>               a.o:(main)"]
}

test noinhibit_exec_downgrades_undefined_errors_to_warnings {
  let unit = source_unit("a.o", true)
  let resolution = symbols.resolve([unit])?
  let relaxed = unresolved.references(resolution, {...plain_request(), noinhibit_exec: true}, unresolved.MissingError)
  assert relaxed.errors.is_empty()
  assert relaxed.warnings.len() == 1
}

test a_hidden_undefined_symbol_is_an_error_even_when_ignored {
  let hidden = symbol("missing", abi.STB_GLOBAL, 0, 2, object.Undefined, 0)
  let unit = unit("a.o", [null_section(), code(".text")], [global("main", object.InSection(1)), hidden], [[], [reloc(0, 2)]])
  let resolution = symbols.resolve([unit])?
  let finding = unresolved.references(resolution, {...plain_request(), report_undefined: false}, unresolved.MissingIgnore)
  assert finding.errors.len() == 1
  assert finding.errors[0].starts_with("undefined symbol: missing\n")
}

test a_dso_definition_satisfies_a_plain_reference_but_not_a_hidden_one {
  let plain = source_unit("a.o", true)
  let resolution = symbols.resolve([plain])?
  let foreign: Map[Bool] = {missing: true}
  let ok = unresolved.references(resolution, plain_request(), unresolved.MissingError, foreign)
  assert ok.errors.is_empty() and ok.warnings.is_empty()
  var locals = [null_symbol(), symbol("<stdin>", abi.STB_LOCAL, 4, 0, object.Absolute, 0), symbol("main", abi.STB_LOCAL, 2, 0, object.InSection(1), 0, 16)]
  let hidden = symbol("missing", abi.STB_GLOBAL, 0, 2, object.Undefined, 0)
  let unit = object.Object(name: "b.o",  machine: request.Amd64,  sections: [null_section(), code(".text", 16)],  symbols: object.columns_of_symbols(locals + [hidden]),  first_global: locals.len(),  relocations: object.columns_of_relocation_sections([[], [reloc(4, locals.len())]]))
  let hidden_resolution = symbols.resolve([unit])?
  let refused = unresolved.references(hidden_resolution, plain_request(), unresolved.MissingError, foreign)
  assert refused.errors.len() == 1 and refused.errors[0].starts_with("undefined symbol: missing\n")
}

test a_shared_output_only_imports_undefined_names_that_may_stay_undefined {
  let plain = source_unit("a.o", true)
  let resolution = plan.Resolution(
    objects: [plain],
    sites: {},
    imports: {missing: true},
    output_kind: request.Shared,
  )
  let ignored = unresolved.references(resolution, {...plain_request(), output_kind: request.Shared, report_undefined: false}, unresolved.MissingIgnore)
  assert ignored.errors.is_empty() and ignored.warnings.is_empty()
  let warned = unresolved.references(resolution, {...plain_request(), output_kind: request.Shared, report_undefined: true, error_unresolved: false}, unresolved.MissingWarn)
  assert warned.errors.is_empty() and warned.warnings.len() == 1
  let refused = unresolved.references(resolution, {...plain_request(), output_kind: request.Shared, report_undefined: true}, unresolved.MissingError)
  assert refused.errors.len() == 1
}

# ---- shared library undefined symbols ----

pure shlib(name: Str, needed: List[Str], symbols: List[unresolved.ShlibSymbol]) -> unresolved.ShlibFile {
  unresolved.ShlibFile(name: name, soname: name, needed: needed, symbols: symbols)
}

pure ssym(name: Str, version: Str, undefined: Bool, default_version: Bool = false, bind: Int = abi.STB_GLOBAL) -> unresolved.ShlibSymbol {
  unresolved.ShlibSymbol(name: name, version: version, default_version: default_version, undefined: undefined, bind: bind, visibility: 0)
}

test shlib_undefined_reports_only_when_the_libraries_are_complete_and_the_symbol_stays_undefined {
  let bar = shlib("libbar.so", ["libfoo.so"], [ssym("foo", "", true)])
  let foo = shlib("libfoo.so", [], [ssym("foo", "", false)])
  let empty_foo = shlib("libfoo.so", [], [])
  let req = {...plain_request(), output_kind: request.Pie}
  assert unresolved.shlib_undefined([], {}, [bar], req).is_empty()
  assert unresolved.shlib_undefined([], {}, [bar, foo], req).is_empty()
  assert unresolved.shlib_undefined([], {}, [bar, empty_foo], req) == [
    "libbar.so: --no-allow-shlib-undefined: undefined symbol: foo",
  ]
  let public = unit("a.o", [null_section(), code(".text")], [symbol("foo", abi.STB_GLOBAL, 0, 0, object.InSection(1), 0)])
  assert unresolved.shlib_undefined([public], symbols.resolve([public])?.sites, [bar, empty_foo], req).is_empty()
  let hidden = unit("b.o", [null_section(), code(".text")], [symbol("foo", abi.STB_GLOBAL, 0, 2, object.InSection(1), 0)])
  assert unresolved.shlib_undefined([hidden], symbols.resolve([hidden])?.sites, [bar, empty_foo], req).len() == 1
  let shared = {...req, output_kind: request.Shared}
  assert unresolved.shlib_undefined([], {}, [bar, empty_foo], shared).is_empty()
  assert unresolved.shlib_undefined([], {}, [bar, empty_foo], {...shared, allow_shlib_undefined: false}).len() == 1
}

test shlib_undefined_matches_versions_and_ignores_weak_references {
  let bar = shlib("libbar.so", [], [ssym("foo", "V1", true)])
  let unversioned_foo = shlib("libfoo.so", [], [ssym("foo", "", false)])
  let versioned_foo = shlib("libfoo.so", [], [ssym("foo", "V1", false, true)])
  let req = {...plain_request(), output_kind: request.Pie}
  assert unresolved.shlib_undefined([], {}, [bar, versioned_foo], req).is_empty()
  assert unresolved.shlib_undefined([], {}, [bar, unversioned_foo], req).len() == 1
  let weak = shlib("libbaz.so", [], [ssym("foo", "", true, false, abi.STB_WEAK)])
  assert unresolved.shlib_undefined([], {}, [weak, unversioned_foo], req).is_empty()
}

test discarded_comdat_reports_the_prevailing_object_and_is_fatal_under_noinhibit_exec {
  let winner = unit("winner.o", [null_section(), code(".text")], [])
  let gone = {...symbol("gone", abi.STB_GLOBAL, 0, 0, object.Undefined, 0), discarded_from: 0}
  let loser = unit("loser.o", [null_section(), code(".text")], [global("main", object.InSection(1)), gone], [[], [reloc(0, 2)]])
  let objects = [winner, loser]
  let sites = symbols.resolve(objects)?.sites
  let base = unresolved.discarded_comdat(objects, sites, {}, plain_request())
  assert base == [
    "loser.o: gone refers to a discarded COMDAT section probably due to an ODR violation\n>>> prevailing definition is in winner.o",
  ], base.join(" | ")
  let fatal = unresolved.discarded_comdat(objects, sites, {}, {...plain_request(), noinhibit_exec: true})
  assert fatal.len() == 1 and fatal[0].starts_with("fatal: loser.o: gone refers")
  let resolved = unresolved.discarded_comdat(objects, {gone: plan.Site(object: 0, symbol: 0)}, {}, plain_request())
  assert resolved.is_empty()
}

# ---- common and symbol type warnings ----

test common_symbol_warnings_name_each_loser_of_a_merged_common {
  let first = unit("a.o", [null_section(), section(".bss", abi.SHT_NOBITS, 3, 4)], [symbol("foo", abi.STB_GLOBAL, 0, 0, object.Common, 4, 4)])
  let second = unit("b.o", [null_section(), section(".bss", abi.SHT_NOBITS, 3, 8)], [symbol("foo", abi.STB_GLOBAL, 0, 0, object.Common, 8, 8)])
  let third = unit("c.o", [null_section(), section(".bss", abi.SHT_NOBITS, 3, 8)], [symbol("foo", abi.STB_GLOBAL, 0, 0, object.Common, 8, 8)])
  let real = unit("d.o", [null_section(), code(".text")], [global("foo", object.InSection(1))])
  assert symbols.common_warnings([first, second, third]) == [
    "a.o: multiple common symbols: foo",
    "c.o: multiple common symbols: foo",
  ]
  assert symbols.common_warnings([first, real]) == [
    "a.o: multiple common symbols: foo",
  ]
}

test type_mismatches_report_the_two_definitions_using_stt_names {
  let first = unit("a.o", [null_section(), code(".text")], [symbol("times", abi.STB_GLOBAL, 1, 0, object.InSection(1), 4)])
  let foreign = [symbols.ForeignFile(name: "libc.so", symbols: [symbols.ForeignSymbol(name: "times", kind: 2)])]
  let resolution = symbols.resolve([first])?
  assert symbols.type_mismatches([first], foreign, resolution.sites) == [
    "symbol type mismatch: times\n>>> defined in a.o as STT_OBJECT\n>>> defined in libc.so as STT_FUNC",
  ]
  assert symbols.type_mismatches([first], [symbols.ForeignFile(name: "libc.so", symbols: [symbols.ForeignSymbol(name: "times", kind: 5)])], resolution.sites).is_empty()
}

# ---- wrap and undefined-glob in archive selection ----

type Role = {name: Str, kind: Str}

pure def(name: Str) -> Role { Role(name: name, kind: "def") }
pure need(name: Str) -> Role { Role(name: name, kind: "need") }

pure role_entry(role: Role, at: Int) -> Bytes {
  if role.kind == "def" { build.symbol(at, 18, 1, 0, 4) } else { build.symbol(at, 16, 0, 0, 0) }
}

pure object_of(roles: List[Role]) -> Bytes {
  let names = build.strings([bytes.from_text(role.name) for role in roles])
  var table = [build.symbol(0, 0, 0, 0, 0)]
  for index, role in roles { table += [role_entry(role, names.offsets[index])] }
  build.file(build.Spec(sections: [
    build.Section(name: b".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, data: b"\x90\x90\x90\x90"),
    build.Section(name: b".symtab", kind: abi.SHT_SYMTAB, align: 8, entry_size: 24, link: 3, info: 1, data: bytes.concat(table)),
    build.Section(name: b".strtab", kind: abi.SHT_STRTAB, data: names.data),
  ])).data
}

type Member = {name: Str, roles: List[Role]}

pure member(name: Str, roles: List[Role]) -> Member { Member(name: name, roles: roles) }

pure padded(size: Int) -> Int { size + size % 2 }

pure packed(members: List[Member]) -> Bytes {
  let bodies = [object_of(each.roles) for each in members]
  var names: List[Str] = []
  var owners: List[Int] = []
  for at, each in members {
    for role in each.roles {
      if role.kind == "def" { names += [role.name]; owners += [at] }
    }
  }
  let probe = ar.index_body(false, [0 for _ in owners], names)
  var start = 8 + 60 + padded(probe.len())
  var offsets: List[Int] = []
  var at = start
  for body in bodies {
    offsets += [at]
    at += 60 + padded(body.len())
  }
  var parts: List[Bytes] = [ar.member("/", ar.index_body(false, [offsets[owner] for owner in owners], names))]
  for index, each in members { parts += [ar.member(each.name + "/", bodies[index])] }
  ar.whole(parts)
}

pure plain(name: Str, roles: List[Role]) -> selection.Source {
  selection.Source(name: name, data: object_of(roles))
}

pure library(name: Str, members: List[Member]) -> selection.Source {
  selection.Source(name: name, data: packed(members))
}

pure chosen_with(sources: List[selection.Source], wrap: List[Str], globs: List[Str]) -> List[Str] {
  match selection.select_with(sources, [], [], LIMITS, wrap: wrap, globs: globs) {
    Ok(objects) => [each.name for each in objects]
    Err(problem) => [f"error: {problem.message}"]
  }
}

# The undefined names the selected objects refer to, in input order.
pure referenced_names(sources: List[selection.Source], wrap: List[Str]) -> List[Str] {
  match selection.select_with(sources, [], [], LIMITS, wrap: wrap) {
    Ok(objects) => {
      var found: List[Str] = []
      for unit in objects {
        let table = unit.symbols
        for index in range(unit.first_global, object.symbol_count(table)) {
          if object.symbol_undefined(table, index) { found += [table.names[index]] }
        }
      }
      found
    }
    Err(_) => []
  }
}

test wrap_renames_only_undefined_references {
  let main = plain("main.o", [def("main"), need("foo"), need("__real_foo")])
  let wrapper = library("lib.a", [member("wrap.o", [def("__wrap_foo")])])
  let real = library("real.a", [member("foo.o", [def("foo")])])
  # A wrapped reference looks for __wrap_foo, so it pulls the member defining it.
  assert chosen_with([main, wrapper], ["foo"], []) == ["main.o", "lib.a(wrap.o)"]
  # __real_foo becomes foo, pulling the member that defines foo.
  assert chosen_with([main, real], ["foo"], []) == ["main.o", "real.a(foo.o)"]
  assert referenced_names([main, wrapper], ["foo"]) == ["__wrap_foo", "foo"]
}

test a_wrapped_symbol_may_start_with_real {
  let main = plain("main.o", [def("main"), need("__real_bar")])
  let wrapper = library("lib.a", [member("wrap.o", [def("__wrap___real_bar")])])
  assert chosen_with([main, wrapper], ["__real_bar"], []) == ["main.o", "lib.a(wrap.o)"]
  assert referenced_names([main, wrapper], ["__real_bar"]) == ["__wrap___real_bar"]
}

test undefined_glob_pulls_matching_members_and_rejects_a_bad_pattern {
  let main = plain("main.o", [def("main")])
  let lib = library("lib.a", [member("foo.o", [def("foo")]), member("foobar.o", [def("foobar")]), member("baz.o", [def("baz")])])
  assert chosen_with([main, lib], [], ["foo*"]) == ["main.o", "lib.a(foo.o)", "lib.a(foobar.o)"]
  assert chosen_with([main, lib], [], ["nowhere"]) == ["main.o"]
  assert chosen_with([main, lib], [], ["[bad"]) == ["error: --undefined-glob: invalid pattern: [bad"]
}

# ---- garbage collection roots ----

pure gc_unit(sections: List[object.Section], globals: List[object.Symbol], relocations: List[List[object.Relocation]]) -> object.Object {
  unit("a.o", sections, globals, relocations)
}

pure kept(result: gc.Collected) -> List[Int] {
  [section.kind for section in result.objects[0].sections]
}

test require_defined_and_undefined_glob_are_gc_roots {
  let sections = [null_section(), code(".text.main"), code(".text.keep"), code(".text.globbed"), code(".text.dead")]
  let unit = gc_unit(sections, [
    global("_start", object.InSection(1)),
    global("required", object.InSection(2)),
    global("foo_thing", object.InSection(3)),
  ], [[], [], [], [], []])
  let resolution = symbols.resolve([unit])?
  let base = {...plain_request(), gc_sections: true}
  let plain = gc.collect(resolution, base)?
  assert kept(plain) == [0, 1, 0, 0, 0]
  let required = gc.collect(resolution, {...base, require_defined: ["required"]})?
  assert kept(required) == [0, 1, 1, 0, 0]
  let globbed = gc.collect(resolution, {...base, undefined_globs: ["foo*"]})?
  assert kept(globbed) == [0, 1, 0, 1, 0]
}

test init_and_fini_symbols_are_gc_roots_with_their_defaults_and_options {
  let sections = [null_section(), code(".text.main"), code(".text.myinit"), code(".text._init"), code(".text._fini")]
  let unit = gc_unit(sections, [
    global("_start", object.InSection(1)),
    global("myinit", object.InSection(2)),
    global("_init", object.InSection(3)),
    global("_fini", object.InSection(4)),
  ], [[], [], [], [], []])
  let resolution = symbols.resolve([unit])?
  let base = {...plain_request(), gc_sections: true}
  assert kept(gc.collect(resolution, base)?) == [0, 1, 0, 1, 1]
  let custom = gc.collect(resolution, {...base, init: "myinit"})?
  assert kept(custom) == [0, 1, 1, 0, 1]
}

test a_hidden_reference_is_not_defined_by_a_shared_library_plt_stub {
  let hidden = symbol("private_helper", abi.STB_GLOBAL, 0, 2, object.Undefined, 0)
  let caller = unit("a.o", [null_section(), code(".text")], [global("main", object.InSection(1)), hidden], [[], [reloc(0, 2)]])
  let linker = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [null_section(), section(".plt", abi.SHT_PROGBITS, TEXT, 16)], 
    symbols: object.columns_of_symbols([null_symbol(), global("private_helper", object.InSection(1))]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
  var imports: Map[Bool] = {}
  imports["private_helper"] = true
  let resolution = symbols.resolve([caller, linker], imports: imports)?
  let finding = unresolved.references(resolution, plain_request(), unresolved.MissingError)
  assert finding.errors.len() == 1
  assert finding.errors[0].starts_with("undefined symbol: private_helper\n")
}
