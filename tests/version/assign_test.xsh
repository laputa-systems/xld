use src.version.assign
use src.version.versions

pure script(text: Str) -> assign.Script {
  assign.Script(source: "a.ver", versions: versions.parse("a.ver", text) ?? [])
}

pure listing(text: Str) -> assign.Listing {
  assign.Listing(source: "a.list", patterns: versions.parse_dynamic_list("a.list", text) ?? [])
}

pure sym(name: Str) -> assign.Symbol {
  assign.Symbol(name: name, file: "a.o", object: 0)
}

pure named(names: List[Str]) -> List[assign.Symbol] {
  [sym(name) for name in names]
}

pure solve(scripts: List[Str], names: List[Str], options: assign.Options) -> assign.Assignment {
  let result = assign.assign([script(text) for text in scripts], [], named(names), options)
  match result {
    Ok(done) => done
    Err(_) => assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  }
}

pure slots(done: assign.Assignment) -> List[assign.Slot] {
  [placed.slot for placed in done.symbols]
}

pure shared() -> assign.Options {
  assign.Options(shared: true)
}

pure failure_of(scripts: List[Str], lists: List[assign.Listing], symbols: List[assign.Symbol], options: assign.Options) -> Str {
  match assign.assign([script(text) for text in scripts], lists, symbols, options) {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message, ..}) => message
    Err(failure.LinkError.Usage {message, ..}) => message
    Err(_) => "other"
  }
}

use src.contracts.failure

test exact_names_beat_patterns_and_later_versions_beat_earlier {
  let done = solve(["V1 { b*; foo; }; V2 { local: bar; ba*; }; V3 { ba*; };"], ["foo", "bar", "baz", "bat", "qux"], shared())
  assert slots(done) == [assign.Versioned(2, false), assign.Local, assign.Versioned(4, false), assign.Versioned(4, false), assign.Global]
  assert [placed.exported for placed in done.symbols] == [true, false, true, true, true]
}

test local_loses_to_any_global_pattern_however_late {
  let done = solve(["V1 { global: b*; }; V2 { local: ba*; };"], ["bar"], shared())
  assert slots(done) == [assign.Versioned(2, false)]
  let reversed = solve(["V1 { local: ba*; }; V2 { global: b*; };"], ["bar"], shared())
  assert slots(reversed) == [assign.Versioned(3, false)]
}

test first_exact_name_wins_across_local_and_global {
  assert slots(solve(["V1 { local: foo; }; V2 { foo; };"], ["foo"], shared())) == [assign.Local]
  assert slots(solve(["V1 { foo; }; V2 { local: foo; };"], ["foo"], shared())) == [assign.Versioned(2, false)]
}

test last_star_gives_the_version_of_unmatched_names {
  let done = solve(["V1 { foo; local: *; };"], ["foo", "bar"], shared())
  assert slots(done) == [assign.Versioned(2, false), assign.Local]
  assert [placed.exported for placed in done.symbols] == [true, false]
  let global_star = solve(["V1 { local: foo; }; V2 { *; };"], ["foo", "bar"], assign.Options())
  assert slots(global_star) == [assign.Local, assign.Versioned(3, false)]
  assert [placed.exported for placed in global_star.symbols] == [false, true]
  let last = solve(["V1 { *; }; V2 { local: *; };"], ["bar"], assign.Options())
  assert slots(last) == [assign.Local]
}

test anonymous_node_is_global_and_unversioned_and_defines_no_version {
  let done = solve(["{ global: foo; local: *; };"], ["foo", "bar"], assign.Options())
  assert slots(done) == [assign.Global, assign.Local]
  assert done.definitions.is_empty()
  assert [placed.exported for placed in done.symbols] == [true, false]
}

test definitions_keep_order_parents_and_count_from_two {
  let done = solve(["V1 { a; }; V2 { b; } V1; V3 { c; } V2;"], ["a", "b", "c"], shared())
  assert [d.name for d in done.definitions] == ["V1", "V2", "V3"]
  assert [d.index for d in done.definitions] == [2, 3, 4]
  assert done.definitions[0].parents.is_empty()
  assert done.definitions[1].parents == ["V1"]
  assert done.definitions[2].parents == ["V2"]
  assert slots(done) == [assign.Versioned(2, false), assign.Versioned(3, false), assign.Versioned(4, false)]
}

test earlier_definitions_and_several_scripts_continue_the_numbering {
  let options = assign.Options(shared: true, versions: ["lib.so"])
  let done = solve(["V1 { a; };", "V2 { b; };"], ["a", "b"], options)
  assert [d.name for d in done.definitions] == ["lib.so", "V1", "V2"]
  assert [d.index for d in done.definitions] == [2, 3, 4]
  assert slots(done) == [assign.Versioned(3, false), assign.Versioned(4, false)]
}

test later_script_beats_earlier_for_wildcards_and_first_for_exact_names {
  let done = solve(["V1 { a*; x; };", "V2 { a*; x; };"], ["ab", "x"], shared())
  assert slots(done) == [assign.Versioned(3, false), assign.Versioned(2, false)]
}

test extern_cpp_patterns_read_the_demangled_name {
  let script = script("V1 { extern \"C++\" { ns::f*; }; };")
  let mangled = assign.Symbol(name: "_ZN2ns3fooEv", demangled: "ns::foo()", file: "a.o", object: 0)
  let other = assign.Symbol(name: "_ZN2ns3barEv", demangled: "ns::bar()", file: "a.o", object: 0)
  let plain = assign.Symbol(name: "ns::foo()", file: "a.o", object: 0)
  let done = assign.assign([script], [], [mangled, other, plain], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(done) == [assign.Versioned(2, false), assign.Global, assign.Versioned(2, false)]
}

test unversioned_names_in_an_executable_are_not_exported {
  let done = solve([], ["foo"], assign.Options())
  assert slots(done) == [assign.Global]
  assert [placed.exported for placed in done.symbols] == [false]
  assert [placed.exported for placed in solve([], ["foo"], assign.Options(export_dynamic: true)).symbols] == [true]
  assert [placed.exported for placed in solve([], ["foo"], shared()).symbols] == [true]
}

test local_names_are_never_exported_and_versioned_names_always {
  let script = "V1 { foo; local: bar; };"
  let done = solve([script], ["foo", "bar"], assign.Options())
  assert [placed.exported for placed in done.symbols] == [true, false]
}

test hidden_visibility_and_exclude_libs_stop_export {
  let hidden = assign.Symbol(name: "foo", file: "a.o", object: 0, hidden: true)
  let excluded = assign.Symbol(name: "bar", file: "a.o", object: 0, exclude_libs: true)
  let plain = sym("baz")
  let done = assign.assign([script("V1 { foo; bar; baz; };")], [], [hidden, excluded, plain], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in done.symbols] == [false, true, true]
  let bare = assign.assign([], [], [hidden, excluded, plain], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in bare.symbols] == [false, false, true]
}

test dynamic_list_data_exports_data_but_not_functions {
  let data = assign.Symbol(name: "d", file: "a.o", object: 0)
  let func = assign.Symbol(name: "f", file: "a.o", object: 0, is_func: true)
  let done = assign.assign([], [], [data, func], assign.Options(dynamic_list_data: true)) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in done.symbols] == [true, false]
}

test symbols_a_shared_library_refers_to_are_exported_unless_local_or_hidden {
  let used = assign.Symbol(name: "used", file: "a.o", object: 0, referenced_by_shared: true)
  let hidden = assign.Symbol(name: "hid", file: "a.o", object: 0, referenced_by_shared: true, hidden: true)
  let local = assign.Symbol(name: "loc", file: "a.o", object: 0, referenced_by_shared: true)
  let plain = sym("plain")
  let done = assign.assign([script("V1 { local: loc; };")], [], [used, hidden, local, plain], assign.Options()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in done.symbols] == [true, false, false, false]
}

test dynamic_list_exports_matches_in_an_executable_even_local_ones {
  let lists = [listing("{ foo; ba*; extern \"C++\" { ns::*; }; };")]
  let hidden = assign.Symbol(name: "bat", file: "a.o", object: 0, hidden: true)
  let cpp = assign.Symbol(name: "_ZN2ns1fEv", demangled: "ns::f()", file: "a.o", object: 0)
  let symbols = [sym("foo"), sym("bar"), sym("qux"), hidden, cpp, sym("loc")]
  let done = assign.assign([script("{ local: *; };")], lists, symbols, assign.Options()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in done.symbols] == [true, true, false, false, true, false]
  assert slots(done)[0] == assign.Local
}

test dynamic_list_exports_nothing_more_in_a_shared_object {
  let lists = [listing("{ foo; };")]
  let done = assign.assign([script("{ local: *; };")], lists, named(["foo", "bar"]), shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert [placed.exported for placed in done.symbols] == [false, false]
}

test suffix_names_make_hidden_and_default_versions {
  let script = "V1 { }; V2 { };"
  let done = solve([script], ["foo@V1", "foo@@V2", "bar@V2"], shared())
  assert slots(done) == [assign.Versioned(2, true), assign.Versioned(3, false), assign.Versioned(3, true)]
  assert [placed.exported for placed in done.symbols] == [true, true, true]
}

test suffix_with_empty_version_is_global_even_when_a_script_says_local {
  let done = solve(["V1 { }; "], ["foo@@"], shared())
  assert slots(done) == [assign.Global]
  let hidden_by_star = solve(["V1 { local: *; };"], ["foo@@", "bar"], shared())
  assert slots(hidden_by_star) == [assign.Global, assign.Local]
  assert [placed.exported for placed in hidden_by_star.symbols] == [true, false]
}

test suffix_names_do_not_match_exact_script_names_but_match_wildcards {
  let done = solve(["V1 { local: foo; };"], ["foo@V9"], assign.Options(shared: true, versions: ["V9"]))
  assert slots(done) == [assign.Versioned(2, true)]
  let exe_exact = solve(["V1 { foo; };"], ["foo@V1"], assign.Options())
  assert [placed.exported for placed in exe_exact.symbols] == [false]
  let exe_wild = solve(["V1 { fo*; };"], ["foo@V1"], assign.Options())
  assert [placed.exported for placed in exe_wild.symbols] == [true]
  assert slots(exe_wild) == [assign.Versioned(2, true)]
}

test undefined_suffix_version_fails_in_a_shared_object_and_means_global_in_an_executable {
  let symbols = [sym("foo@NOPE")]
  assert failure_of(["V1 { };"], [], symbols, shared()) == "a.o: symbol foo has undefined version NOPE"
  let exe = assign.assign([script("V1 { };")], [], symbols, assign.Options(export_dynamic: true)) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(exe) == [assign.Global]
  assert [placed.exported for placed in exe.symbols] == [true]
  let first = [sym("a@X"), sym("b@Y")]
  assert failure_of([], [], first, shared()) == "a.o: symbol a has undefined version X"
}

test suffix_in_an_executable_needs_an_exported_symbol_and_a_defined_version {
  let script = "V1 { };"
  let skipped = solve([script], ["foo@V1"], assign.Options())
  assert slots(skipped) == [assign.Global]
  let kept = solve([script], ["foo@V1"], assign.Options(export_dynamic: true))
  assert slots(kept) == [assign.Versioned(2, true)]
  let none = solve([], ["foo@V1"], assign.Options(export_dynamic: true))
  assert slots(none) == [assign.Global]
  assert [placed.exported for placed in none.symbols] == [true]
}

test versioned_definition_hides_the_plain_symbol_of_its_object {
  let symbols = [sym("foo"), sym("foo@@V1")]
  let done = assign.assign([script("V1 { };")], [], symbols, shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(done)[1] == assign.Versioned(2, false)
  let hidden = assign.assign([script("V1 { };")], [], [sym("foo"), sym("foo@V1")], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(hidden) == [assign.Local, assign.Versioned(2, true)]
  assert [placed.exported for placed in hidden.symbols] == [false, true]
}

test plain_symbol_with_another_version_or_object_stays {
  let other = assign.Symbol(name: "foo", file: "b.o", object: 1)
  let done = assign.assign([script("V1 { }; V2 { foo; };")], [], [other, sym("foo@V1")], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(done) == [assign.Versioned(3, false), assign.Versioned(2, true)]
  let same = assign.assign([script("V1 { }; V2 { foo; };")], [], [sym("foo"), sym("foo@V1")], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(same) == [assign.Versioned(3, false), assign.Versioned(2, true)]
}

test plain_symbol_with_the_stars_version_is_hidden_by_a_suffix_definition {
  let done = solve(["V1 { foo; };"], ["foo", "foo@V1"], assign.Options(shared: true, versions: ["x"]))
  assert slots(done) == [assign.Local, assign.Versioned(3, true)]
  let starred = assign.assign([script("V1 { }; V2 { *; };")], [], [sym("foo"), sym("foo@V1")], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert slots(starred) == [assign.Local, assign.Versioned(2, true)]
}

test symver_alias_is_reported_for_one_place {
  let a = assign.Symbol(name: "foo", file: "a.o", object: 0, place: 7)
  let b = assign.Symbol(name: "foo@V1", file: "a.o", object: 0, place: 7)
  let c = assign.Symbol(name: "bar", file: "a.o", object: 0, place: 8)
  let d = assign.Symbol(name: "bar@V1", file: "a.o", object: 0, place: 9)
  let done = assign.assign([script("V1 { };")], [], [a, b, c, d], shared()) ?? assign.Assignment(symbols: [], definitions: [], unmatched: [], aliases: [])
  assert done.aliases == [assign.Alias(plain: 0, versioned: 1)]
}

test exact_names_no_object_defines_are_reported_once_with_their_version {
  let done = solve(["V1 { foo; gone; local: missing; w*; }; V2 { gone; later; };", "{ elsewhere; };"], ["foo"], assign.Options(foreign: ["elsewhere"]))
  assert [u.name for u in done.unmatched] == ["gone", "missing", "later"]
  assert [u.version for u in done.unmatched] == ["V1", "V1", "V2"]
  assert [u.source for u in done.unmatched] == ["a.ver", "a.ver", "a.ver"]
  let anonymous = solve(["{ gone; };"], [], assign.Options())
  assert [u.version for u in anonymous.unmatched] == ["global"]
}

test a_symbol_known_only_with_a_suffix_does_not_match_its_plain_script_name {
  let done = solve(["V1 { foo; };"], ["foo@V1"], shared())
  assert [u.name for u in done.unmatched] == ["foo"]
  let default = solve(["V1 { foo; };"], ["foo@@V1"], shared())
  assert default.unmatched.is_empty()
}

test unreadable_patterns_fail_by_name {
  assert failure_of(["V1 { a[; };"], [], [sym("a")], shared()) == "invalid version pattern: a["
  let bad = [listing("{ b[; };")]
  assert failure_of([], bad, [sym("a")], shared()) == "a.list: invalid dynamic list entry: b["
}

test many_symbols_against_many_exact_names_stay_fast {
  var text = "V1 { "
  var names: List[Str] = []
  for index in range(3000) {
    text += f"sym{index}; "
    names += [f"sym{index}", f"other{index}"]
  }
  text += "};"
  let done = solve([text], names, shared())
  assert done.symbols.len() == 6000
  assert slots(done)[0] == assign.Versioned(2, false)
  assert slots(done)[1] == assign.Global
  assert slots(done)[5998] == assign.Versioned(2, false)
  assert done.unmatched.is_empty()
}

test output_is_the_same_for_the_same_input {
  let first = solve(["V1 { a*; local: b*; }; V2 { *; };"], ["ab", "ba", "c@V1", "c"], shared())
  let second = solve(["V1 { a*; local: b*; }; V2 { *; };"], ["ab", "ba", "c@V1", "c"], shared())
  assert first == second
}
