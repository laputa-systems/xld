##! The value expressions of a linker script: numbers, ADDR(), SIZEOF(), `+`, `-` and parentheses.
##! Same subset as the donor's: no other operators, no suffixes such as K or M, no octal.

use src.contracts.failure
use src.script.tokens

## A value expression. Num holds an unsigned 64-bit literal as its two's complement word.
export enum Expr { Num(Int), Addr(Str), Sizeof(Str), Add(Expr, Expr), Sub(Expr, Expr) }

## An expression and the position after it.
export type Parsed = {value: Expr, at: Int}

const MAX_DEPTH = 64
const MAX_TOKENS = 4096

pure digit(b: Int) -> Int {
  if b >= 48 and b <= 57 {
    b - 48
  } else if b >= 97 and b <= 102 {
    b - 87
  } else if b >= 65 and b <= 70 {
    b - 55
  } else {
    -1
  }
}

pure hex(digits: List[Int]) -> Int? {
  var value = 0
  var significant = 0
  for d in digits {
    if d < 0 { return null }
    if value != 0 or d != 0 { significant += 1 }
    if significant > 16 { return null }
    value = value.word_shl(4).word_or(d)
  }
  value
}

# head * 10 + last as a 64-bit word, for head <= 1844674407370955161 and last <= 9 with no overflow of Int on the way.
pure wrap10(head: Int, last: Int) -> Int {
  if head < 922337203685477580 {
    head * 10 + last
  } else if head == 922337203685477580 {
    if last <= 7 { head * 10 + last } else { -9223372036854775807 - 1 + (last - 8) }
  } else {
    (head - 1844674407370955161) * 10 + last - 6
  }
}

pure decimal(digits: List[Int]) -> Int? {
  if digits.is_empty() { return null }
  var head = 0
  for d in digits[..digits.len() - 1] {
    if d < 0 or d > 9 or head > 184467440737095516 { return null }
    head = head * 10 + d
  }
  let last = digits[digits.len() - 1]
  if last < 0 or last > 9 or head > 1844674407370955161 or (head == 1844674407370955161 and last > 5) { return null }
  wrap10(head, last)
}

## Reads an unsigned 64-bit literal as the donor does: `0x` or `0X` and hex digits, else decimal digits.
## No sign, no underscore, no suffix. A value of 2^63 or more comes back as its two's complement word.
## Null when the text is not such a literal or does not fit.
export pure number(text: Str) -> Int? {
  let octets = bytes.from_text(text)
  let second = octets.byte_at(1) ?? 0
  let hexadecimal = octets.byte_at(0) == 48 and (second == 120 or second == 88)
  let digits = [digit(b) for b in (if hexadecimal { octets[2..] } else { octets })]
  if hexadecimal {
    if digits.is_empty() { null } else { hex(digits) }
  } else {
    decimal(digits)
  }
}

pure primary(script: tokens.Script, at: Int, depth: Int) -> Result[Parsed, failure.LinkError] {
  let text = tokens.text_at(script, at)
  if text == null { return Err(tokens.fail_at(script, at, "unexpected EOF in expression")) }
  if text == "(" {
    if depth >= MAX_DEPTH {
      return Err(failure.LinkError.Limit(limit: "script_expression_depth", message: f"{script.name}:{tokens.line_at(script, at)}: expression nests deeper than {MAX_DEPTH}"))
    }
    let inner = expression(script, at + 1, depth + 1)?
    let next = tokens.expect(script, inner.at, ")")?
    return Ok(Parsed(value: inner.value, at: next))
  }
  if text == "ADDR" or text == "SIZEOF" {
    let open = tokens.expect(script, at + 1, "(")?
    let section = tokens.text_at(script, open)
    if section == null { return Err(tokens.fail_at(script, open, "expected section name, but got EOF")) }
    if section == ")" { return Err(tokens.fail_at(script, open, "expected section name")) }
    let next = tokens.expect(script, open + 1, ")")?
    let name = script.tokens[open].value
    return Ok(Parsed(value: if text == "ADDR" { Addr(name) } else { Sizeof(name) }, at: next))
  }
  let value = number(text)
  if value == null { return Err(tokens.fail_at(script, at, "malformed expression")) }
  Ok(Parsed(value: Num(value), at: at + 1))
}

## Parses `primary (('+' | '-') primary)*` from token `at`, left to right. `depth` counts open parentheses.
export pure expression(script: tokens.Script, at: Int, depth: Int) -> Result[Parsed, failure.LinkError] {
  let first = primary(script, at, depth)?
  var value = first.value
  var next = first.at
  while tokens.text_at(script, next) == "+" or tokens.text_at(script, next) == "-" {
    let plus = tokens.text_at(script, next) == "+"
    let right = primary(script, next + 1, depth)?
    value = if plus { Add(value, right.value) } else { Sub(value, right.value) }
    next = right.at
    if next - at > MAX_TOKENS {
      return Err(failure.LinkError.Limit(limit: "script_expression_size", message: f"{script.name}:{tokens.line_at(script, at)}: expression longer than {MAX_TOKENS} tokens"))
    }
  }
  Ok(Parsed(value: value, at: next))
}
