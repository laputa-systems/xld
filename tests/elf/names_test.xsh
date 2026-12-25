use src.elf.names

# Bytes that begin, continue, or break UTF-8 sequences, and the lead of the escape characters.
const PARTS = [0, 65, 127, 128, 158, 159, 160, 191, 192, 194, 223, 224, 237, 239, 240, 244, 245, 255]

test valid_text_is_unchanged {
  for text in ["", "main", "_ZN3foo3barEv", "caf\u{e9}", "\u{1f980}", "back\\slash", "\u{f77f}", "\u{f800}"] {
    assert names.decode(bytes.from_text(text)) == text
    assert names.encode(text) == bytes.from_text(text)
  }
}

test an_invalid_byte_becomes_one_private_character {
  assert names.decode(b"a\xffb") == "a\u{f7ff}b"
  assert names.decode(b"\x80") == "\u{f780}"
  assert names.encode("a\u{f7ff}b") == b"a\xffb"
}

test a_character_that_looks_like_an_escape_does_not_collide_with_one {
  let escaped = names.decode(b"\xff")
  let genuine = names.decode(bytes.from_text("\u{f7ff}"))
  assert escaped != genuine
  assert names.encode(genuine) == bytes.from_text("\u{f7ff}")
  assert names.encode(escaped) == b"\xff"
}

test every_byte_string_round_trips_and_no_two_share_a_name {
  var seen: Map[Str] = {}
  var count = 0
  for first in PARTS {
    for second in PARTS {
      for third in PARTS {
        let raw = bytes.from_ints([first, second, third])?
        let text = names.decode(raw)
        assert names.encode(text) == raw, f"{raw.hex()} does not round trip"
        let known = seen.get(text) ?? raw.hex()
        assert known == raw.hex(), f"{raw.hex()} shares a name with {known}"
        seen[text] = raw.hex()
        count += 1
      }
    }
  }
  assert count == 5832
}

test short_strings_of_every_byte_round_trip {
  for value in range(256) {
    let raw = bytes.from_ints([value])?
    assert names.encode(names.decode(raw)) == raw
    let framed = bytes.from_ints([97, value, 98])?
    assert names.encode(names.decode(framed)) == framed
  }
}

test overlong_surrogate_and_truncated_forms_are_escaped {
  assert names.decode(b"\xc0\x80") == "\u{f7c0}\u{f780}"
  assert names.decode(b"\xed\xa0\x80") == "\u{f7ed}\u{f7a0}\u{f780}"
  assert names.decode(b"\xf4\x90\x80\x80") == "\u{f7f4}\u{f790}\u{f780}\u{f780}"
  assert names.decode(b"\xe2\x82") == "\u{f7e2}\u{f782}"
  assert names.decode(b"\xe2\x82\xac") == "\u{20ac}"
}
