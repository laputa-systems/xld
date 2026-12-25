##! Values that options carry: numbers in C syntax, hexadecimal addresses, build ids, escaped strings and name=value pairs.
##! The messages are the donor's.

use src.contracts.failure
use src.contracts.request

const MIN_INT = -9223372036854775807 - 1

pure usage(message: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: message)
}

# The value of an ASCII digit in the radix, or null.
pure digit_value(byte: Int, radix: Int) -> Int? {
  var found: Int? = null
  if byte >= 48 and byte <= 57 { found = byte - 48 }
  if byte >= 97 and byte <= 102 { found = byte - 87 }
  if byte >= 65 and byte <= 70 { found = byte - 55 }
  if found != null and found >= radix { return null }
  found
}

# The width of one half of the unsigned 64-bit value, so that decimal steps never leave the signed range.
const HALF = 4294967296

# Folds decimal digits into the unsigned 64-bit value held in a signed word; null when it does not fit or a digit is
# wrong.
pure fold_decimal(digits: Str) -> Int? {
  if digits.is_empty() { return null }
  var high = 0
  var low = 0
  for index in range(digits.byte_len()) {
    let step = digit_value(digits.byte_at(index) ?? 0, 10)
    if step == null { return null }
    let wide = low * 10 + step
    let upper = high * 10 + wide / HALF
    if upper >= HALF { return null }
    high = upper
    low = wide % HALF
  }
  high.word_shl(32).word_or(low)
}

# Folds digits into an unsigned 64-bit value held in a signed word; null when it does not fit or a digit is wrong.
pure fold_digits(digits: Str, radix: Int) -> Int? {
  if radix == 10 { return fold_decimal(digits) }
  if digits.is_empty() { return null }
  var value = 0
  for index in range(digits.byte_len()) {
    let step = digit_value(digits.byte_at(index) ?? 0, radix)
    if step == null { return null }
    if radix == 16 {
      if value.word_shr(60) != 0 { return null }
      value = value.word_shl(4).word_or(step)
    } else {
      if value.word_shr(61) != 0 { return null }
      value = value.word_shl(3).word_or(step)
    }
  }
  value
}

# Wraps bytes.from_ints, which fails on a value outside 0 through 255.
pure bytes_of(values: List[Int]) -> Result[Bytes, failure.LinkError] {
  match bytes.from_ints(values) {
    Ok(built) => Ok(built)
    Err(_) => Err(usage("a byte value is out of range"))
  }
}

pure is_space(byte: Int) -> Bool {
  byte == 32 or (byte >= 9 and byte <= 13)
}

## Parses an integer in C syntax: decimal, `0x` hexadecimal or leading-zero octal, with a sign and leading blanks.
## Values up to 2^64-1 fit; those at or above 2^63 are held as their negative two's complement word.
export pure c_number(text: Str) -> Int? {
  var start = 0
  while start < text.byte_len() and is_space(text.byte_at(start) ?? 0) { start += 1 }
  var rest = text.byte_slice(start)
  var negative = false
  if rest.starts_with("-") {
    negative = true
    rest = rest.byte_slice(1)
  } else if rest.starts_with("+") {
    rest = rest.byte_slice(1)
  }
  var value: Int? = null
  if rest.starts_with("0x") or rest.starts_with("0X") {
    value = fold_digits(rest.byte_slice(2), 16)
  } else if rest.starts_with("0") {
    value = fold_digits(rest, 8)
  } else {
    value = fold_digits(rest, 10)
  }
  if value == null { return null }
  if negative and value != MIN_INT { return 0 - value }
  value
}

## The donor's `parse_number`: an optional minus, then a C number. `opt` names the option in the message.
export pure number(opt: Str, value: Str) -> Result[Int, failure.LinkError] {
  var digits = value
  var negative = false
  if value.starts_with("-") {
    negative = true
    digits = value.byte_slice(1)
  }
  let parsed = c_number(digits)
  if parsed == null { return Err(usage(f"option -{opt}: not a number: {value}")) }
  if negative and parsed != MIN_INT { return Ok(0 - parsed) }
  Ok(parsed)
}

## Parses hexadecimal digits with an optional `0x`.
export pure hex(opt: Str, value: Str) -> Result[Int, failure.LinkError] {
  var digits = value
  if value.starts_with("0x") or value.starts_with("0X") { digits = value.byte_slice(2) }
  let parsed = fold_digits(digits, 16)
  if parsed == null { return Err(usage(f"option -{opt}: not a hexadecimal number")) }
  Ok(parsed)
}

## The bytes of `--build-id=0xHEX`.
export pure build_id_bytes(arg: Str) -> Result[Bytes, failure.LinkError] {
  let digits = arg.byte_slice(2)
  if digits.is_empty() or digits.byte_len() % 2 != 0 { return Err(usage(f"invalid build-id: {arg}")) }
  var values: List[Int] = []
  for index in range(digits.byte_len() / 2) {
    let high = digit_value(digits.byte_at(index * 2) ?? 0, 16)
    let low = digit_value(digits.byte_at(index * 2 + 1) ?? 0, 16)
    if high == null or low == null { return Err(usage(f"invalid build-id: {arg}")) }
    values += [high * 16 + low]
  }
  bytes_of(values)
}

## The bytes of `--package-metadata`, with `%XX` escapes decoded.
export pure package_metadata(arg: Str) -> Result[Bytes, failure.LinkError] {
  var values: List[Int] = []
  var index = 0
  while index < arg.byte_len() {
    let byte = arg.byte_at(index) ?? 0
    if byte == 37 {
      let high = digit_value(arg.byte_at(index + 1) ?? 0, 16)
      let low = digit_value(arg.byte_at(index + 2) ?? 0, 16)
      if high == null or low == null { return Err(usage(f"--package-metadata: invalid string: {arg}")) }
      values += [high * 16 + low]
      index += 3
    } else {
      values += [byte]
      index += 1
    }
  }
  bytes_of(values)
}

## A `NAME=VALUE` option value.
export type Pair = {name: Str, value: Str}

## Splits `NAME=VALUE` at the first `=`. The value must not be empty.
export pure name_value(option: Str, arg: Str) -> Result[Pair, failure.LinkError] {
  let at = arg.find("=")
  if at == null or at + 1 >= arg.byte_len() { return Err(usage(f"{option}: syntax error: {arg}")) }
  Ok(Pair(name: arg.byte_slice(0, at), value: arg.byte_slice(at + 1)))
}

## Parses the value of `--defsym=NAME=VALUE`: a number, or else the name of a symbol.
export pure defsym(arg: Str) -> Result[request.Defsym, failure.LinkError] {
  let pair = name_value("-defsym", arg)?
  var digits = pair.value
  var negative = false
  if digits.starts_with("-") {
    negative = true
    digits = digits.byte_slice(1)
  } else if digits.starts_with("+") {
    digits = digits.byte_slice(1)
  }
  var parsed: Int? = null
  var numeric = false
  if digits.starts_with("0x") or digits.starts_with("0X") {
    numeric = true
    parsed = fold_digits(digits.byte_slice(2), 16)
  } else if !digits.is_empty() and digit_value(digits.byte_at(0) ?? 0, 10) != null {
    var all_digits = true
    for index in range(digits.byte_len()) {
      if digit_value(digits.byte_at(index) ?? 0, 10) == null { all_digits = false }
    }
    if all_digits {
      numeric = true
      parsed = fold_digits(digits, 10)
    }
  }
  if !numeric { return Ok(request.Defsym(name: pair.name, value: request.DefsymSymbol(pair.value))) }
  if parsed == null { return Err(usage(f"-defsym: not a number: {pair.value}")) }
  if negative and parsed != MIN_INT { parsed = 0 - parsed }
  Ok(request.Defsym(name: pair.name, value: request.DefsymAddress(parsed ?? 0)))
}

# A `--section-order` number: decimal or `0x` hexadecimal.
pure order_value(text: Str) -> Int? {
  if text.starts_with("0x") or text.starts_with("0X") { return fold_digits(text.byte_slice(2), 16) }
  fold_digits(text, 10)
}

pure is_section_name(token: Str) -> Bool {
  let first = token.byte_at(0) ?? 0
  let starts = (first >= 48 and first <= 57) or (first >= 65 and first <= 90) or (first >= 97 and first <= 122) or first == 95 or first == 46
  starts and token.fields().len() == 1
}

## Parses `--section-order`.
export pure section_order(arg: Str) -> Result[List[request.SectionOrder], failure.LinkError] {
  var orders: List[request.SectionOrder] = []
  var first_section = true
  for token in arg.replace("\t", with: " ").split(" ") {
    if token.is_empty() { continue }
    if token.upper() in ["TEXT", "DATA", "RODATA", "BSS"] {
      orders += [request.OrderGroup(token)]
    } else if token.starts_with("=") and order_value(token.byte_slice(1)) != null {
      orders += [request.OrderAddress(order_value(token.byte_slice(1)) ?? 0)]
    } else if token.starts_with("%") and order_value(token.byte_slice(1)) != null {
      orders += [request.OrderAlign(order_value(token.byte_slice(1)) ?? 0)]
    } else if token.starts_with("!") and token.byte_len() > 1 {
      orders += [request.OrderSymbol(token.byte_slice(1))]
    } else if is_section_name(token) or token in ["EHDR", "PHDR"] {
      if token == "EHDR" and !first_section {
        return Err(usage(f"--section-order: EHDR must be the first section specifier: {arg}"))
      }
      first_section = false
      orders += [request.OrderSection(token)]
    } else {
      return Err(usage(f"--section-order: parse error: {arg}"))
    }
  }
  Ok(orders)
}
