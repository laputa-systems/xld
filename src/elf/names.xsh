##! Names from ELF files as text. A name may hold bytes that are not UTF-8, but Str must be UTF-8.

# An invalid byte B (128 to 255) becomes the character U+F700+B, which is the three bytes EF, 9E or 9F, 80+B%64.
# Text that already holds a character in U+F780..U+F7FF is escaped byte by byte as well, so no two names meet.
const LEAD = 239
const FIRST_MARK = 158
const MARK_PAGES = 2

pure has_lookalike(raw: Bytes) -> Bool {
  if raw.find(b"\xef") == null { return false }
  raw.find(b"\xef\x9e") != null or raw.find(b"\xef\x9f") != null
}

pure mark(byte: Int) -> Bytes {
  match bytes.from_ints([LEAD, FIRST_MARK + (byte - 128) / 64, 128 + byte % 64]) {
    Ok(piece) => piece
    Err(_) => b""
  }
}

pure continuation(byte: Int?, low: Int, high: Int) -> Bool {
  byte != null and byte >= low and byte <= high
}

# Length of the well-formed UTF-8 sequence that starts at raw[at], or 0.
pure sequence_length(raw: Bytes, at: Int) -> Int {
  let lead = raw.byte_at(at) ?? 0
  let second = raw.byte_at(at + 1)
  if lead < 128 { return 1 }
  if lead >= 194 and lead <= 223 { return if continuation(second, 128, 191) { 2 } else { 0 } }
  if lead >= 224 and lead <= 239 {
    let low = if lead == 224 { 160 } else { 128 }
    let high = if lead == 237 { 159 } else { 191 }
    return if continuation(second, low, high) and continuation(raw.byte_at(at + 2), 128, 191) { 3 } else { 0 }
  }
  if lead >= 240 and lead <= 244 {
    let low = if lead == 240 { 144 } else { 128 }
    let high = if lead == 244 { 143 } else { 191 }
    return if continuation(second, low, high) and continuation(raw.byte_at(at + 2), 128, 191) and continuation(raw.byte_at(at + 3), 128, 191) { 4 } else { 0 }
  }
  0
}

## Reads a name's bytes as text. Valid UTF-8 is returned unchanged. Each byte that is not part of a valid UTF-8 sequence
## becomes U+F700 plus the byte, and a valid character that is itself in U+F780..U+F7FF is escaped byte by byte, so that
## two different byte strings never give the same text. encode is the inverse.
export pure decode(raw: Bytes) -> Str {
  if !has_lookalike(raw) {
    match raw.utf8() {
      Ok(text) => return text
      Err(_) => ()
    }
  }
  var parts: List[Bytes] = []
  var resume = 0
  for at in range(raw.len()) {
    if at < resume { continue }
    let width = sequence_length(raw, at)
    let page = raw.byte_at(at + 1) ?? 0
    let lookalike = width == 3 and raw.byte_at(at) == LEAD and page >= FIRST_MARK and page < FIRST_MARK + MARK_PAGES
    if width == 0 or lookalike {
      parts += [mark(raw.byte_at(at) ?? 0)]
      resume = at + 1
    } else {
      parts += [raw.slice(at, length: width)]
      resume = at + width
    }
  }
  # Every piece is valid UTF-8 or a mark, so the decoding cannot fail.
  match bytes.concat(parts).utf8() {
    Ok(text) => text
    Err(_) => ""
  }
}

## Writes a name decoded by decode back as the bytes it came from. Text that never came from decode is written as UTF-8.
export pure encode(text: Str) -> Bytes {
  let raw = bytes.from_text(text)
  if !has_lookalike(raw) { return raw }
  var parts: List[Bytes] = []
  var resume = 0
  for at in range(raw.len()) {
    if at < resume { continue }
    let page = raw.byte_at(at + 1) ?? 0
    let last = raw.byte_at(at + 2) ?? 0
    if raw.byte_at(at) == LEAD and page >= FIRST_MARK and page < FIRST_MARK + MARK_PAGES and last >= 128 and last <= 191 {
      parts += [bytes.from_ints([128 + (page - FIRST_MARK) * 64 + last % 64]) ?? b""]
      resume = at + 3
    } else {
      parts += [raw.slice(at, length: 1)]
      resume = at + 1
    }
  }
  bytes.concat(parts)
}
