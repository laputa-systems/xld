use src.demangle.demangle

const TABLE = p"tests/demangle/names.tsv"

proc rows() -> Result[List[List[Str]], Error] {
  var found: List[List[Str]] = []
  for line in TABLE.lines()? {
    if line.starts_with("#") or line.trim().is_empty() { continue }
    found += [line.split("\t")]
  }
  Ok(found)
}

test recorded_names_demangle_to_the_recorded_text {
  let table = rows()?
  var wrong: List[Str] = []
  for row in table {
    let actual = demangle.demangle(row[0])
    if actual != row[1] { wrong += [f"{row[0]}: {actual}, expected {row[1]}"] }
  }
  assert table.len() >= 80, f"only {table.len()} recorded names"
  assert wrong.is_empty(), wrong.join("\n")
}

test the_donor_tests_names_read_both_ways {
  assert demangle.demangle("_ZN2ns7versionEv") == "ns::version()"
  assert demangle.demangle_cpp("_ZN2ns7versionEv") == "ns::version()"
  assert demangle.demangle_rust("_ZN2ns7versionEv") == "ns::versionv"
  assert demangle.demangle("_Z3fooii") == "foo(int, int)"
  assert demangle.demangle("Pi") == "Pi"
  assert demangle.demangle_rust("_RNCINkXs25_NgCsbmNqQUJIY6D_4core5sliceINyB9_4IterhENuNgNoBb_4iter8iterator8Iterator9rpositionNCNgNpB9_6memchr7memrchrs_0E0Bb_") == "<core::slice::Iter<u8> as core::iter::iterator::Iterator>::rposition::<core::slice::memchr::memrchr::{closure#1}>::{closure#0}"
}

test diagnostics_demangle_by_object_kind_and_can_be_disabled {
  assert demangle.display("_ZN2ns7versionEv", false) == "ns::version()"
  assert demangle.display("_ZN2ns7versionEv", true) == "ns::versionv"
  assert demangle.display("_RNCINkXs25_NgCsbmNqQUJIY6D_4core5sliceINyB9_4IterhENuNgNoBb_4iter8iterator8Iterator9rpositionNCNgNpB9_6memchr7memrchrs_0E0Bb_", false) == "<core::slice::Iter<u8> as core::iter::iterator::Iterator>::rposition::<core::slice::memchr::memrchr::{closure#1}>::{closure#0}"
  assert demangle.shown("_Z3fooii", true, false) == "foo(int, int)"
  assert demangle.shown("_Z3fooii", false, false) == "_Z3fooii"
  assert demangle.shown("Pi", true, false) == "Pi"
}

test names_that_are_not_mangled_come_back_unchanged {
  for name in ["", "main", "_start", "_", "_Z", "_R", "_RN", "_ZN", "_ZNE", "_Zfoo", "foo.cold", "_Z3foo\u{e9}", "_ZN3foo3barE.", "_ZN\u{e9}E"] {
    assert demangle.demangle(name) == name, f"{name} changed"
  }
}

test truncated_and_damaged_names_never_fail {
  let table = rows()?
  var seen = 0
  for index, row in table {
    if index % 7 != 0 { continue }
    let name = row[0]
    for cut in range(name.byte_len()) {
      let part = name.byte_slice(0, cut)
      let text = demangle.demangle(part)
      assert text.byte_len() <= 65536
      seen += 1
    }
    for at in range(name.byte_len()) {
      if at % 3 != 0 { continue }
      for mark in ["0", "9", "_", "E", "S", "I", "N", "T", "Z", "n"] {
        let damaged = name.byte_slice(0, at) + mark + name.byte_slice(at + 1)
        assert demangle.demangle(damaged).byte_len() <= 65536
        seen += 1
      }
    }
  }
  assert seen > 1000
}

test recursion_depth_is_bounded {
  let ok = demangle.demangle("_Z1f" + "P".repeat(100)? + "i")
  assert ok == "f(int" + "*".repeat(100)? + ")"
  let deep = "_Z1f" + "P".repeat(5000)? + "i"
  assert demangle.demangle(deep) == deep
  let nested = "_Z1f" + "N1a".repeat(2000)? + "E"
  assert demangle.demangle(nested) == nested
  let rust = "_RINvC1a1f" + "I".repeat(5000)? + "C1b" + "E".repeat(5000)?
  assert demangle.demangle(rust) == rust
  let backrefs = "_RNvB_1a"
  assert demangle.demangle(backrefs) == backrefs
}

# The text of substitution number n in S<seq>_ form: base 36, with S_ for the first.
pure sequence_of(n: Int) -> Str {
  if n == 0 { return "" }
  let digits = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  var rest = n - 1
  var out = ""
  while true {
    out = digits.byte_slice(rest % 36, 1) + out
    rest = rest / 36
    if rest == 0 { break }
  }
  out
}

# Each pair repeats the previous one twice through a substitution, so the text doubles with every level.
pure doubling(levels: Int) -> Str {
  var name = "_Z1fSt4pairIiiE"
  var latest = 1
  for level in range(levels) {
    let seq = "S" + sequence_of(latest) + "_"
    name += f"St4pairI{seq}{seq}E"
    latest += 2
  }
  name
}

test output_length_is_bounded {
  let small = doubling(5)
  assert demangle.demangle(small) != small
  assert demangle.demangle(small).byte_len() > 1000
  let large = doubling(40)
  assert demangle.demangle(large) == large
}

test the_same_name_gives_the_same_text {
  let table = rows()?
  for row in table {
    assert demangle.demangle(row[0]) == demangle.demangle(row[0])
  }
}
