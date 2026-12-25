##! Splits a linker script into words, quoted strings and punctuation, each with its line.
##! The grammar of a word is the donor's: letters, digits, bytes from 0x80 and `_.$/\~=+[]*?-!^:`.

use src.contracts.failure

## One token. A quoted string keeps its quotes in `text` and loses them in `value`. `start` and
## `end` are byte offsets in the script. `punct` marks one unquoted byte that cannot be part of a word.
export type Token = {text: Str, value: Str, line: Int, start: Int, end: Int, quoted: Bool, punct: Bool}

## A tokenized script. `last_line` is the line the script ends on, for errors at its end.
export type Script = {name: Str, source: Bytes, tokens: List[Token], last_line: Int}

## Fails with `NAME:LINE: message`.
export pure malformed_at(name: Str, line: Int, message: Str) -> failure.LinkError {
  failure.LinkError.Malformed(input: name, message: f"{name}:{line}: {message}")
}

## Refuses a feature by name with `NAME:LINE: unsupported: FEATURE`.
export pure refuse(name: Str, line: Int, feature: Str) -> failure.LinkError {
  failure.LinkError.Unsupported(feature: feature, message: f"{name}:{line}: unsupported: {feature}")
}

pure word_table() -> List[Bool] {
  let punctuation = [95, 46, 36, 47, 92, 126, 61, 43, 91, 93, 42, 63, 45, 33, 94, 58]
  [b >= 128 or (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b in punctuation for b in range(256)]
}

pure newlines(data: Bytes, from: Int, to: Int) -> Int {
  var count = 0
  for b in data[from..to] {
    if b == 10 { count += 1 }
  }
  count
}

pure not_utf8(name: Str, line: Int) -> failure.LinkError {
  refuse(name, line, "a script token that is not UTF-8")
}

pure make(name: Str, data: Bytes, line: Int, start: Int, end: Int, quoted: Bool, punct: Bool) -> Result[Token, failure.LinkError] {
  let from = if quoted { start + 1 } else { start }
  let to = if quoted { end - 1 } else { end }
  match data[start..end].utf8() {
    Ok(text) => {
      match data[from..to].utf8() {
        Ok(value) => Ok(Token(text: text, value: value, line: line, start: start, end: end, quoted: quoted, punct: punct))
        Err(_) => Err(not_utf8(name, line))
      }
    }
    Err(_) => Err(not_utf8(name, line))
  }
}

## Tokenizes a script. Comments (`/* */` and `#` to the end of the line) and white space are dropped.
export pure tokenize(name: Str, data: Bytes) -> Result[Script, failure.LinkError] {
  let word = word_table()
  let size = data.len()
  var tokens: List[Token] = []
  var line = 1
  var at = 0
  while at < size {
    let c = data.byte_at(at) ?? 0
    if c == 10 {
      line += 1
      at += 1
    } else if c == 32 or (c >= 9 and c <= 13) {
      at += 1
    } else if c == 47 and data.byte_at(at + 1) == 42 {
      let close = data.find(b"*/", start: at + 2) ?? -1
      if close < 0 { return Err(malformed_at(name, line, "unclosed comment")) }
      line += newlines(data, at, close)
      at = close + 2
    } else if c == 35 {
      at = data.find(b"\n", start: at) ?? size
    } else if c == 34 {
      let close = data.find(b"\"", start: at + 1) ?? -1
      if close < 0 { return Err(malformed_at(name, line, "unclosed string literal")) }
      tokens += [make(name, data, line, at, close + 1, true, false)?]
      line += newlines(data, at, close)
      at = close + 1
    } else {
      var end = at + 1
      if word[c] {
        while end < size and word[data.byte_at(end) ?? 0] { end += 1 }
      }
      tokens += [make(name, data, line, at, end, false, !word[c])?]
      at = end
    }
  }
  Ok(Script(name: name, source: data, tokens: tokens, last_line: line))
}

## The text of token `at`, or null at the end of the script.
export pure text_at(script: Script, at: Int) -> Str? {
  if at < script.tokens.len() { script.tokens[at].text } else { null }
}

## The line of token `at`, or the last line at the end of the script.
export pure line_at(script: Script, at: Int) -> Int {
  if at < script.tokens.len() { script.tokens[at].line } else { script.last_line }
}

## Fails at token `at`.
export pure fail_at(script: Script, at: Int, message: Str) -> failure.LinkError {
  malformed_at(script.name, line_at(script, at), message)
}

## Consumes the token `expected` and returns the next position.
export pure expect(script: Script, at: Int, expected: Str) -> Result[Int, failure.LinkError] {
  let found = text_at(script, at)
  if found == null { return Err(fail_at(script, at, f"expected '{expected}', but got EOF")) }
  if found != expected { return Err(fail_at(script, at, f"expected '{expected}'")) }
  Ok(at + 1)
}
