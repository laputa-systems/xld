use src.contracts.failure
use src.version.matcher
use src.version.versions

# The index of the version a name gets, -1 for a hidden name and -2 for a name the script leaves alone.
pure verdict(script: Str, name: Str) -> Int {
  verdict_of(script, name, null)
}

pure verdict_of(script: Str, name: Str, demangled: Str?) -> Int {
  let list = versions.parse("a.ver", script) ?? []
  let compiled = matcher.build(list)
  match compiled {
    Ok(built) => placed(matcher.lookup(built, name, demangled))
    Err(_) => -3
  }
}

pure placed(found: matcher.Binding?) -> Int {
  if found == null { return -2 }
  match found {
    matcher.Hidden => -1
    matcher.Versioned(index) => index
  }
}

test apply_version_script_exact_name_beats_wildcard {
  let script = "V1 { b*; }; V2 { local: bar; }; V3 { baz; };"
  assert verdict(script, "bar") == -1
  assert verdict(script, "baz") == 2
  assert verdict(script, "bat") == 0
  assert verdict("V1 { *a*; }; V2 { local: foo; };", "foo") == -1
  assert verdict("V1 { foo; }; V2 { local: *; };", "foo") == 0
}

test apply_version_script_first_exact_name_wins {
  let script = "VER1 { foo; };\nVER2 { foo; b*; };\n"
  assert verdict(script, "foo") == 0
  assert verdict(script, "bar") == 1
  assert verdict("V { local: foo; global: foo; };", "foo") == -1
  assert verdict("V { global: foo; local: foo; };", "foo") == 0
}

test apply_version_script_later_wildcard_beats_earlier {
  assert verdict("ver1 { global: f*o; local: *; }; ver2 { global: b*; };", "foo") == 0
  assert verdict("ver1 { global: f*o; local: *; }; ver2 { global: b*; };", "bar") == 1
  assert verdict("ver1 { global: f*o; local: *; }; ver2 { global: b*; };", "baz") == 1
  assert verdict("A { x*; }; B { *y; }; C { x?y; };", "xay") == 2
  assert verdict("A { x*; }; B { *y; };", "xay") == 1
  assert verdict("A { *y; }; B { x*; };", "xay") == 1
}

test apply_version_script_local_is_below_every_global_pattern {
  let script = "{ global: *; *foo_*; local: *foo*; };"
  assert verdict(script, "xyz") == 0
  assert verdict(script, "foo_bar") == 0
  assert verdict(script, "foo123") == -1
  assert verdict("V { local: a*; global: *a; };", "aa") == 0
  assert verdict("V { global: *a; local: a*; };", "aa") == 0
}

test apply_version_script_star_alone_has_the_lowest_priority {
  assert verdict("VER_X1 { global: *; local: b*; };", "foo") == 0
  assert verdict("VER_X1 { global: *; local: b*; };", "bar") == -1
  assert verdict("{ global: *; local: foo; };", "foobar") == 0
  assert verdict("{ global: *; local: foo; };", "foo") == -1
  assert verdict("{ local: *; global: xyz; foo*bar*[abc]x; };", "other") == -1
  assert verdict("{ local: *; global: xyz; foo*bar*[abc]x; };", "xyz") == 0
  assert verdict("{ local: *; global: xyz; foo*bar*[abc]x; };", "foobarzx") == -1
  assert verdict("{ local: *; global: xyz; foo*bar*[abc]x; };", "foo123bar456bx") == 0
  assert verdict("{ local: *; global: xyz; foo*bar*[abc]x; };", "foo123bar456c") == -1
}

test apply_version_script_last_star_sets_the_default {
  assert verdict("V1 { *; }; V2 { local: *; };", "anything") == -1
  assert verdict("V1 { local: *; }; V2 { *; };", "anything") == 1
  assert verdict("V1 { foo; };", "other") == -2
  assert verdict("V1 { foo; };", "foo") == 0
  assert verdict("V1 { global: ?oo; local: *; }; V2 { global: b?r; };", "foo") == 0
  assert verdict("V1 { global: ?oo; local: *; }; V2 { global: b?r; };", "bar") == 1
  assert verdict("V1 { global: ?oo; local: *; }; V2 { global: b?r; };", "baz") == -1
}

test apply_version_script_bracket_patterns {
  assert verdict("VER1 { foo[12]; }; VER2 {};", "foo1") == 0
  assert verdict("VER1 { foo[12]; }; VER2 {};", "foo2") == 0
  assert verdict("VER1 { foo[12]; }; VER2 {};", "foo3") == -2
}

test apply_version_script_cpp_patterns_read_the_demangled_name {
  let script = "{ global: extern \"C++\" { foo::bar; vtable*foo::*; }; local: *; };"
  assert verdict_of(script, "_ZN3foo3barE", "foo::bar") == 0
  assert verdict_of(script, "bar", null) == -1
  assert verdict_of(script, "_ZTVN3foo3BarE", "vtable for foo::Bar") == 0
  assert verdict_of(script, "_ZN3foo3Bar1fEv", "foo::Bar::f()") == -1
  assert verdict_of("{ extern \"C++\" { foo; }; local: *; };", "foo", null) == 0
}

test apply_version_script_exact_name_beats_cpp_pattern {
  let script = "V1 { extern \"C++\" { x*; }; }; V2 { local: xyz; };"
  assert verdict_of(script, "xyz", "xyz") == -1
  assert verdict_of(script, "xab", "xab") == 0
}

test apply_version_script_quoted_names_are_literal {
  assert verdict("V1 { \"a*b\"; local: *; };", "a*b") == 0
  assert verdict("V1 { \"a*b\"; local: *; };", "axb") == -1
  assert verdict("V1 { global: \"a\\b\"; local: *; };", "a\\b") == 0
  assert verdict("V1 { \"a[b\"; };", "a[b") == 0
}

test apply_version_script_invalid_pattern_fails_the_build {
  let bad = versions.parse("b.ver", "VER1 { foo[12; };") ?? []
  assert bad.len() == 1
  match matcher.build(bad) {
    Ok(_) => assert false, "a pattern with an open bracket was accepted"
    Err(failure.LinkError.Usage {message}) => assert message == "invalid version pattern: foo[12"
    Err(_) => assert false, "wrong error"
  }
}

test apply_version_script_lists_exact_names_for_diagnostics {
  let list = versions.parse("a.ver", "V1 { foo; b*; }; V2 { local: bar; foo; };") ?? []
  let built = matcher.build(list) ?? matcher.Matcher(exact: {}, exacts: [], plain: [], demangled: [], fallback: null)
  assert [item.name for item in built.exacts] == ["foo", "bar", "foo"]
}

test mark_dynamic_symbols_matches_exact_wildcard_and_cpp {
  let entries = versions.parse_dynamic_list("d.list", "{ foo; bar*; extern \"C++\" { ns::f*; }; };") ?? []
  let list = matcher.build_list(entries) ?? matcher.Listed(exact: {}, names: [], plain: [], demangled: [])
  assert matcher.listed(list, "foo", null)
  assert !matcher.listed(list, "foobar", null)
  assert matcher.listed(list, "barista", null)
  assert matcher.listed(list, "_ZN2ns1fEv", "ns::f()")
  assert !matcher.listed(list, "_ZN2ms1fEv", "ms::f()")
  assert !matcher.listed(list, "other", null)
  assert list.names == ["foo"]
}

test mark_dynamic_symbols_star_matches_everything {
  let entries = versions.parse_dynamic_list("d.list", "{ *; };") ?? []
  let list = matcher.build_list(entries) ?? matcher.Listed(exact: {}, names: [], plain: [], demangled: [])
  assert matcher.listed(list, "anything", null)
}

test mark_dynamic_symbols_invalid_pattern_fails_the_build {
  let entries = versions.parse_dynamic_list("d.list", "{ a[; };") ?? []
  assert matcher.build_list(entries) is Err(_)
}

test apply_version_script_many_patterns_stay_fast {
  var script = "V1 { "
  for index in range(300) { script += f"sym{index}_*_x; " }
  script += "local: *a*a*a*a*a*a*a*a*b; };"
  let name = ["a" for _ in range(200)].join("")
  assert verdict(script, name) == -2
  assert verdict(script, "sym42_mid_x") == 0
}
