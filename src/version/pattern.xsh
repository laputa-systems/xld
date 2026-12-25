##! Glob patterns for symbol names: `*`, `?`, `[abc]`, `[!abc]`, ranges and backslash, read as the donor's
##! common/glob.rs (Pattern::compile and Pattern::matches) reads them. Names and patterns are bytes.
##! A match takes at most pattern length times name length steps, so `*a*a*a*b` cannot blow up.

use src.contracts.failure

## One element of a compiled pattern: one given byte, any run of bytes, any one byte, or one byte of a set.
export enum Token { Literal(Int), Gap, One, Set(List[Bool]) }

## A compiled pattern.
export type Glob = {text: Str, tokens: List[Token]}

## True when the text holds `*`, `?` or `[`. The donor sends only such names to the matcher; others are exact names.
export pure has_wildcard(text: Str) -> Bool {
  for index in range(text.byte_len()) {
    let byte = text.byte_at(index) ?? 0
    if byte == 42 or byte == 63 or byte == 91 { return true }
  }
  false
}

## Escapes `*`, `?`, `[` and `\` so the matcher reads the text literally.
export pure escape(text: Str) -> Str {
  var parts: List[Str] = []
  for index in range(text.byte_len()) {
    let byte = text.byte_at(index) ?? 0
    if byte == 42 or byte == 63 or byte == 91 or byte == 92 { parts += ["\\"] }
    parts += [text.byte_slice(index, 1)]
  }
  parts.join("")
}

pure bad(text: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: f"invalid version pattern: {text}")
}

type Bracket = {set: List[Bool], next: Int}

# The set of a bracket expression whose `[` is just before `start`, and the index after its `]`.
pure bracket(text: Str, start: Int) -> Result[Bracket, failure.LinkError] {
  let size = text.byte_len()
  var at = start
  var negate = false
  let first = text.byte_at(at) ?? 0
  if at < size and (first == 33 or first == 94) {
    negate = true
    at += 1
  }
  var set = [false for _ in range(256)]
  while at < size {
    var low = text.byte_at(at) ?? 0
    if low == 93 {
      if negate { set = [!flag for flag in set] }
      return Ok(Bracket(set: set, next: at + 1))
    }
    if low == 92 {
      at += 1
      if at >= size { return Err(bad(text)) }
      low = text.byte_at(at) ?? 0
    }
    # The donor looks for `-` at the second byte after any backslash.
    if at + 2 < size and (text.byte_at(at + 1) ?? 0) == 45 {
      var high = text.byte_at(at + 2) ?? 0
      at += 3
      if high == 92 {
        if at >= size { return Err(bad(text)) }
        high = text.byte_at(at) ?? 0
        at += 1
      }
      if high < low { return Err(bad(text)) }
      for byte in range(low, high + 1) { set[byte] = true }
    } else {
      set[low] = true
      at += 1
    }
  }
  Err(bad(text))
}

## Compiles a pattern, or fails with `invalid version pattern` for an unclosed bracket, a reversed range or a trailing backslash.
export pure compile(text: Str) -> Result[Glob, failure.LinkError] {
  var tokens: List[Token] = []
  let size = text.byte_len()
  var at = 0
  var after_star = false
  while at < size {
    let byte = text.byte_at(at) ?? 0
    at += 1
    if byte == 91 {
      let parsed = bracket(text, at)?
      tokens += [Set(parsed.set)]
      at = parsed.next
      after_star = false
    } else if byte == 63 {
      tokens += [One]
      after_star = false
    } else if byte == 42 {
      if !after_star { tokens += [Gap] }
      after_star = true
    } else if byte == 92 {
      if at >= size { return Err(bad(text)) }
      tokens += [Literal(text.byte_at(at) ?? 0)]
      at += 1
      after_star = false
    } else {
      tokens += [Literal(byte)]
      after_star = false
    }
  }
  Ok(Glob(text: text, tokens: tokens))
}

pure accepts(token: Token, byte: Int) -> Bool {
  match token {
    Literal(expected) => expected == byte
    Set(set) => set[byte]
    else => true
  }
}

## True when the whole name matches. Only the latest star is retried, which is enough and keeps the cost at pattern times name.
export pure matches(glob: Glob, name: Str) -> Bool {
  let tokens = glob.tokens
  let count = tokens.len()
  let size = name.byte_len()
  var x = 0
  var y = 0
  var retry_x = -1
  var retry_y = -1
  while x < size or y < count {
    if y < count {
      let token = tokens[y]
      if token is Gap {
        retry_x = x + 1
        retry_y = y
        y += 1
        continue
      }
      if x < size and accepts(token, name.byte_at(x) ?? 0) {
        x += 1
        y += 1
        continue
      }
    }
    if retry_x >= 0 and retry_x <= size {
      x = retry_x
      y = retry_y
    } else {
      return false
    }
  }
  true
}
