use src.version.pattern

pure accepted(text: Str, name: Str) -> Bool {
  let glob = pattern.compile(text) ?? pattern.Glob(text: "", tokens: [])
  pattern.matches(glob, name)
}

pure rejected_pattern(text: Str) -> Bool {
  pattern.compile(text) is Err(_)
}

test star_question_and_literals_common_glob_pattern_matches {
  assert accepted("foo", "foo")
  assert !accepted("foo", "foobar")
  assert accepted("foo*", "foo")
  assert accepted("foo*", "foobar")
  assert accepted("*bar", "foobar")
  assert !accepted("*bar", "foobarx")
  assert accepted("f*o*r", "foobar")
  assert accepted("a?c", "abc")
  assert !accepted("a?c", "ac")
  assert !accepted("a?c", "abbc")
  assert accepted("*", "")
  assert accepted("**a**", "xay")
}

test brackets_common_glob_pattern_compile_accepts_sets_ranges_and_negation {
  assert accepted("foo[12]", "foo1")
  assert accepted("foo[12]", "foo2")
  assert !accepted("foo[12]", "foo3")
  assert accepted("[a-c]d", "bd")
  assert !accepted("[a-c]d", "dd")
  assert accepted("[!x]y", "ay")
  assert !accepted("[!x]y", "xy")
  assert accepted("[^x]y", "ay")
  assert !accepted("[!a-z]", "q")
  assert accepted("[!a-z]", "Q")
  assert accepted("[a-czg-i]", "z")
  assert accepted("[a-czg-i]", "h")
  assert !accepted("[a-czg-i]", "d")
  assert accepted("foo*bar*[abc]x", "foo123bar456bx")
  assert !accepted("foo*bar*[abc]x", "foo123bar456x")
}

test backslash_common_glob_pattern_compile_takes_next_byte_literally {
  assert accepted("a\\*b", "a*b")
  assert !accepted("a\\*b", "axb")
  assert accepted("a\\\\b", "a\\b")
  assert accepted("[$\\]!]", "]")
  assert accepted("[$\\]!]", "$")
  assert !accepted("[$\\]!]", "x")
  assert accepted("[\\a-c]", "b")
}

test malformed_patterns_common_glob_pattern_compile_fail_closed {
  assert rejected_pattern("foo[12")
  assert rejected_pattern("foo[")
  assert rejected_pattern("[c-a]")
  assert rejected_pattern("foo\\")
  assert rejected_pattern("[a\\")
  assert rejected_pattern("[!")
}

test empty_bracket_common_glob_pattern_compile_matches_nothing {
  assert !accepted("[]", "a")
  assert !accepted("[]", "")
}

test non_ascii_bytes_match_as_bytes {
  assert accepted("caf?*", "café")
  assert accepted("caf??", "café")
  assert !accepted("caf?", "café")
  assert accepted("*é", "café")
}

test escape_makes_a_name_literal {
  let text = "a*b?[c\\d"
  assert pattern.escape(text) == "a\\*b\\?\\[c\\\\d"
  assert accepted(pattern.escape(text), text)
  assert !accepted(pattern.escape("a*b"), "axb")
}

test wildcard_detection_follows_the_donor_has_wildcard {
  assert pattern.has_wildcard("a*")
  assert pattern.has_wildcard("a?")
  assert pattern.has_wildcard("a[b]")
  assert !pattern.has_wildcard("a\\b")
  assert !pattern.has_wildcard("plain")
}

test repeated_stars_common_glob_pattern_matches_in_polynomial_time {
  let name = ["a" for _ in range(300)].join("")
  let hard = "*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b"
  assert !accepted(hard, name)
  assert accepted(hard, name + "b")
  assert !accepted("*a*a*a*b", name)
  assert accepted("a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*a", name)
}
