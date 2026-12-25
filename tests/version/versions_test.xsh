use src.contracts.failure
use src.version.versions

pure texts(list: List[versions.Pattern]) -> List[Str] {
  [entry.text for entry in list]
}

pure parsed(text: Str) -> List[versions.Version] {
  versions.parse("a.ver", text) ?? []
}

pure refusal(text: Str) -> Str {
  match versions.parse("a.ver", text) {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message, ..}) => message
    Err(_) => "other"
  }
}

test read_version_script_names_parents_and_both_lists {
  let list = parsed("VER1 { global: foo; bar*; local: *; };\nVER2 { baz; } VER1;\n")
  assert list.len() == 2
  assert list[0].name == "VER1"
  assert list[0].parents.is_empty()
  assert texts(list[0].global) == ["foo", "bar*"]
  assert texts(list[0].local) == ["*"]
  assert list[1].name == "VER2"
  assert list[1].parents == ["VER1"]
  assert texts(list[1].global) == ["baz"]
  assert list[1].local.is_empty()
}

test read_version_script_anonymous_version_alone {
  let list = parsed("{ global: foo; local: *; };")
  assert list.len() == 1
  assert list[0].name == ""
  assert texts(list[0].global) == ["foo"]
  assert texts(list[0].local) == ["*"]
}

test read_version_script_anonymous_version_with_others_fails {
  let message = "a.ver:1: anonymous version tag cannot be combined with other version tags"
  assert refusal("{ foo; }; V1 { bar; };") == message
  assert refusal("V1 { bar; }; { foo; };") == message
  assert refusal("{ foo; }; { bar; };") == message
}

test read_version_script_empty_input_has_no_versions {
  assert parsed("").is_empty()
  assert parsed("  # only a comment\n/* and another */\n").is_empty()
}

test read_version_script_commands_extern_marks_cpp_patterns {
  let list = parsed("V { global: extern \"C++\" { foo::bar; ns::*; }; extern \"C\" { c_name; }; plain; local: *; };")
  assert texts(list[0].global) == ["foo::bar", "ns::*", "c_name", "plain"]
  assert [entry.cpp for entry in list[0].global] == [true, true, false, false]
  assert [entry.cpp for entry in list[0].local] == [false]
}

test read_version_script_commands_empty_extern_and_missing_final_semicolon {
  let list = parsed("VER1 { extern \"C++\" {}; foo; }; VER2 {};")
  assert texts(list[0].global) == ["foo"]
  assert list[1].global.is_empty()
  let last = parsed("{ extern \"C\" { foo }; local: *; };")
  assert texts(last[0].global) == ["foo"]
}

test read_version_script_commands_labels_attached_and_detached {
  let list = parsed("V { global:foo; local : a; global: b; local:*; };")
  assert texts(list[0].global) == ["foo", "b"]
  assert texts(list[0].local) == ["a", "*"]
}

test read_version_script_commands_colons_stay_in_names {
  let list = parsed("V { extern \"C++\" { foo::bar; }; local:*; };")
  assert texts(list[0].global) == ["foo::bar"]
  assert texts(list[0].local) == ["*"]
}

test tokenize_comments_and_lines {
  let words = versions.tokenize("a.ver", "# one\n/* two\nthree */ V {\n foo; };") ?? []
  assert [word.text for word in words] == ["V", "{", "foo", ";", "}", ";"]
  assert words[0].line == 3
  assert words[2].line == 4
}

test unquote_pattern_escapes_wildcards_of_quoted_names {
  let list = parsed("V { \"a*b\"; \"plain\"; \"a\\b\"; \"x?\"; };")
  assert texts(list[0].global) == ["a\\*b", "plain", "a\\b", "x\\?"]
}

test unquote_pattern_cpp_quoted_backslash_is_escaped {
  let list = parsed("V { extern \"C++\" { \"a\\b\"; }; \"a\\b\"; };")
  assert texts(list[0].global) == ["a\\\\b", "a\\b"]
}

test syntax_errors_name_file_and_line {
  assert refusal("V1 { foo }") == "a.ver: expected ';', but got EOF"
  assert refusal("V1 { foo; }") == "a.ver: expected ';', but got EOF"
  assert refusal("V1 { foo;\n bar baz; };") == "a.ver:2: expected ';'"
  assert refusal("V1 foo;") == "a.ver:1: expected '{'"
  assert refusal("V1 { foo; }; }") == "a.ver:1: trailing garbage token"
  assert refusal("V1 { /* open") == "a.ver:1: unclosed comment"
  assert refusal("V1 { \"open") == "a.ver:1: unclosed string literal"
  assert refusal("V1 { extern foo { x; }; };") == "a.ver:1: expected '\"C++\"'"
}

test read_dynamic_list_commands_plain_and_extern {
  let list = versions.parse_dynamic_list("d.list", "{ foo; bar*; extern \"C++\" { ns::f; }; \"q*\"; };") ?? []
  assert texts(list) == ["foo", "bar*", "ns::f", "q\\*"]
  assert [entry.cpp for entry in list] == [false, false, true, false]
}

test read_dynamic_list_commands_requires_semicolons_and_braces {
  let missing = versions.parse_dynamic_list("d.list", "{ foo };")
  assert missing is Err(_)
  assert versions.parse_dynamic_list("d.list", "{ foo; }") is Err(_)
  assert versions.parse_dynamic_list("d.list", "foo;") is Err(_)
  assert versions.parse_dynamic_list("d.list", "{ foo; }; bar") is Err(_)
  let empty = versions.parse_dynamic_list("d.list", "{ };") ?? [versions.Pattern(text: "x", cpp: false, seq: 0)]
  assert empty.is_empty()
}
