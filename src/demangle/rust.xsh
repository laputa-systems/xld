##! Rust symbol names, legacy (_ZN...E) and v0 (_R...), as rustc-demangle prints them without crate hashes.
##! Follows the layout of rustc-demangle's printer; a name it cannot read is an error and the caller keeps the input.

const MAX_DEPTH = 256
const MAX_TEXT = 65536
const MAX_BINDERS = 64
const SMALL_PUNYCODE = 128

## Why a name was not demangled. The caller keeps the original text.
export error RustError = Invalid(message: Str)

# Parser state over the text after _R. bound counts the lifetimes bound by enclosing binders.
type Rs = {s: Str, n: Int, i: Int, base: Int, depth: Int, bound: Int}
type RP = {st: Rs, text: Str}
type RI = {st: Rs, v: Int}
type RId = {st: Rs, ascii: Str, puny: Str}
type RNs = {st: Rs, mark: Str}
type RList = {st: Rs, text: Str, count: Int}

pure invalid() -> RustError { RustError.Invalid("not a Rust name") }

pure peek(st: Rs) -> Str { if st.i >= st.n { "" } else { st.s.byte_slice(st.i, 1) } }

pure advance(st: Rs, count: Int) -> Rs { {...st, i: st.i + count} }

pure next_tag(st: Rs) -> Result[RP, RustError] {
  if st.i >= st.n { return Err(invalid()) }
  Ok(RP(st: advance(st, 1), text: st.s.byte_slice(st.i, 1)))
}

pure limited(text: Str) -> Result[Str, RustError] {
  if text.byte_len() > MAX_TEXT { Err(invalid()) } else { Ok(text) }
}

pure deeper(st: Rs) -> Result[Rs, RustError] {
  if st.depth >= MAX_DEPTH { Err(invalid()) } else { Ok({...st, depth: st.depth + 1}) }
}

pure code_of(c: Str) -> Int { c.byte_at(0) ?? 0 }

pure digit_10(c: Str) -> Int {
  if c == "" { return -1 }
  let code = code_of(c)
  if code >= 48 and code <= 57 { code - 48 } else { -1 }
}

pure digit_62(c: Str) -> Int {
  if c == "" { return -1 }
  let code = code_of(c)
  if code >= 48 and code <= 57 { return code - 48 }
  if code >= 97 and code <= 122 { return code - 87 }
  if code >= 65 and code <= 90 { return code - 29 }
  -1
}

pure integer_62(st: Rs) -> Result[RI, RustError] {
  if peek(st) == "_" { return Ok(RI(st: advance(st, 1), v: 0)) }
  var cur = st
  var value = 0
  while peek(cur) != "_" {
    let digit = digit_62(peek(cur))
    if digit < 0 { return Err(invalid()) }
    # Crate disambiguators fill 64 bits and are never printed; a saturated value cannot be a valid index.
    value = if value > 70000000000000000 { 70000000000000000 } else { value * 62 + digit }
    cur = advance(cur, 1)
  }
  Ok(RI(st: advance(cur, 1), v: value + 1))
}

# A number that is 0 when the tag is absent, else the integer after it plus one.
pure optional_62(st: Rs, tag: Str) -> Result[RI, RustError] {
  if peek(st) != tag { return Ok(RI(st: st, v: 0)) }
  let parsed = integer_62(advance(st, 1))?
  Ok(RI(st: parsed.st, v: parsed.v + 1))
}

pure namespace(st: Rs) -> Result[RNs, RustError] {
  let tag = next_tag(st)?
  let code = code_of(tag.text)
  if code >= 65 and code <= 90 { return Ok(RNs(st: tag.st, mark: tag.text)) }
  if code >= 97 and code <= 122 { return Ok(RNs(st: tag.st, mark: "")) }
  Err(invalid())
}

pure ident(st: Rs) -> Result[RId, RustError] {
  var cur = st
  let is_punycode = peek(cur) == "u"
  if is_punycode { cur = advance(cur, 1) }
  var size = digit_10(peek(cur))
  if size < 0 { return Err(invalid()) }
  cur = advance(cur, 1)
  if size != 0 {
    while digit_10(peek(cur)) >= 0 {
      size = size * 10 + digit_10(peek(cur))
      if size > st.n { return Err(invalid()) }
      cur = advance(cur, 1)
    }
  }
  if peek(cur) == "_" { cur = advance(cur, 1) }
  if cur.i + size > cur.n { return Err(invalid()) }
  let text = cur.s.byte_slice(cur.i, size)
  let after = advance(cur, size)
  if !is_punycode { return Ok(RId(st: after, ascii: text, puny: "")) }
  let split = last_underscore(text)
  let found = if split < 0 { RId(st: after, ascii: "", puny: text) } else { RId(st: after, ascii: text.byte_slice(0, split), puny: text.byte_slice(split + 1)) }
  if found.puny.is_empty() { return Err(invalid()) }
  Ok(found)
}

pure last_underscore(text: Str) -> Int {
  var at = text.byte_len() - 1
  while at >= 0 {
    if text.byte_slice(at, 1) == "_" { return at }
    at -= 1
  }
  -1
}

# Appends a code point as UTF-8, from the numeric value.
pure utf8_of(points: List[Int]) -> Str {
  var out: List[Int] = []
  for point in points {
    if point < 128 {
      out += [point]
    } else if point < 2048 {
      out += [192 + point / 64, 128 + point % 64]
    } else if point < 65536 {
      out += [224 + point / 4096, 128 + point / 64 % 64, 128 + point % 64]
    } else {
      out += [240 + point / 262144, 128 + point / 4096 % 64, 128 + point / 64 % 64, 128 + point % 64]
    }
  }
  match bytes.from_ints(out) {
    Ok(data) => data.decode_lossy()
    Err(_) => ""
  }
}

# The characters of a Punycode identifier, or null when it does not decode in 128 characters.
pure punycode(ascii: Str, puny: Str) -> List[Int]? {
  var out: List[Int] = []
  for index in range(ascii.byte_len()) { out += [code_of(ascii.byte_slice(index, 1))] }
  var at = 0
  var position = 0
  var code = 128
  var damp = 700
  var bias = 72
  let size = puny.byte_len()
  if size == 0 { return null }
  while true {
    var delta = 0
    var weight = 1
    var k = 0
    while true {
      k += 36
      let floor = if k > bias { k - bias } else { 0 }
      let threshold = if floor < 1 { 1 } else if floor > 26 { 26 } else { floor }
      if at >= size { return null }
      let c = code_of(puny.byte_slice(at, 1))
      at += 1
      let digit = if c >= 97 and c <= 122 { c - 97 } else if c >= 48 and c <= 57 { c - 22 } else { return null }
      delta += digit * weight
      if delta > 1000000000000 { return null }
      if digit < threshold { break }
      weight = weight * (36 - threshold)
      if weight > 1000000000000 { return null }
    }
    let length = out.len() + 1
    if length > SMALL_PUNYCODE { return null }
    position += delta
    code += position / length
    position = position % length
    if code > 1114111 or (code >= 55296 and code <= 57343) { return null }
    out = out[0..position] + [code] + out[position..]
    position += 1
    if at >= size { return out }
    delta = delta / damp
    damp = 2
    delta += delta / length
    var steps = 0
    while delta > 455 {
      delta = delta / 35
      steps += 36
    }
    bias = steps + 36 * delta / (delta + 38)
  }
  null
}

pure ident_text(name: RId) -> Str {
  if name.puny.is_empty() { return name.ascii }
  let decoded = punycode(name.ascii, name.puny)
  if decoded != null { return utf8_of(decoded) }
  "punycode{" + (if name.ascii.is_empty() { "" } else { name.ascii + "-" }) + name.puny + "}"
}

pure basic_type(tag: Str) -> Str {
  match tag {
    "b" => "bool"
    "c" => "char"
    "e" => "str"
    "u" => "()"
    "a" => "i8"
    "s" => "i16"
    "l" => "i32"
    "x" => "i64"
    "n" => "i128"
    "i" => "isize"
    "h" => "u8"
    "t" => "u16"
    "m" => "u32"
    "y" => "u64"
    "o" => "u128"
    "j" => "usize"
    "f" => "f32"
    "d" => "f64"
    "z" => "!"
    "p" => "_"
    "v" => "..."
    else => ""
  }
}

pure lifetime(st: Rs, index: Int) -> Result[Str, RustError] {
  if index == 0 { return Ok("'_") }
  if st.bound < index { return Err(invalid()) }
  let depth = st.bound - index
  if depth < 26 {
    let letters = "abcdefghijklmnopqrstuvwxyz"
    return Ok("'" + letters.byte_slice(depth, 1))
  }
  Ok(f"'_{depth}")
}

# Reads a backref and returns a parser positioned at its target, plus the parser after it.
type Back = {inner: Rs, after: Rs}

pure backref(st: Rs) -> Result[Back, RustError] {
  let start = st.i - 1 - st.base
  let target = integer_62(st)?
  if target.v >= start { return Err(invalid()) }
  let inner = deeper({...target.st, i: st.base + target.v})?
  Ok(Back(inner: inner, after: target.st))
}

pure read_path(st: Rs, in_value: Bool) -> Result[RP, RustError] {
  let inner = deeper(st)?
  let found = path_body(inner, in_value)?
  Ok(RP(st: {...found.st, depth: st.depth}, text: limited(found.text)?))
}

pure path_body(st: Rs, in_value: Bool) -> Result[RP, RustError] {
  let tag = next_tag(st)?
  let after = tag.st
  if tag.text == "C" {
    let dis = optional_62(after, "s")?
    let name = ident(dis.st)?
    return Ok(RP(st: name.st, text: ident_text(name)))
  }
  if tag.text == "N" {
    let ns = namespace(after)?
    let base = read_path(ns.st, in_value)?
    let dis = optional_62(base.st, "s")?
    let name = ident(dis.st)?
    let label = ident_text(name)
    if ns.mark != "" {
      let kind = if ns.mark == "C" { "closure" } else if ns.mark == "S" { "shim" } else { ns.mark }
      let named = if label.is_empty() { "" } else { ":" + label }
      return Ok(RP(st: name.st, text: base.text + "::{" + kind + named + f"#{dis.v}" + "}"))
    }
    if label.is_empty() { return Ok(RP(st: name.st, text: base.text)) }
    return Ok(RP(st: name.st, text: base.text + "::" + label))
  }
  if tag.text in ["M", "X", "Y"] {
    var cur = after
    if tag.text != "Y" {
      cur = optional_62(cur, "s")?.st
      cur = read_path(cur, false)?.st
    }
    let own = read_type(cur)?
    var text = "<" + own.text
    cur = own.st
    if tag.text != "M" {
      let tr = read_path(cur, false)?
      text += " as " + tr.text
      cur = tr.st
    }
    return Ok(RP(st: cur, text: text + ">"))
  }
  if tag.text == "I" {
    let base = read_path(after, in_value)?
    let args = list(base.st, GenericArg, ", ")?
    return Ok(RP(st: args.st, text: base.text + (if in_value { "::" } else { "" }) + "<" + args.text + ">"))
  }
  if tag.text == "B" {
    let back = backref(after)?
    let target = read_path(back.inner, in_value)?
    return Ok(RP(st: back.after, text: target.text))
  }
  Err(invalid())
}

# Reads items until E, joined by sep. The closure-free form takes the item reader by name.
pure list(st: Rs, kind: Item, sep: Str) -> Result[RList, RustError] {
  var cur = st
  var parts: List[Str] = []
  while peek(cur) != "E" {
    if cur.i >= cur.n { return Err(invalid()) }
    let one = read_item(kind, cur)?
    parts += [one.text]
    cur = one.st
  }
  Ok(RList(st: advance(cur, 1), text: limited(parts.join(sep))?, count: parts.len()))
}

pure generic_arg(st: Rs) -> Result[RP, RustError] {
  if peek(st) == "L" {
    let index = integer_62(advance(st, 1))?
    return Ok(RP(st: index.st, text: lifetime(st, index.v)?))
  }
  if peek(st) == "K" { return read_const(advance(st, 1), false) }
  read_type(st)
}

# Runs a reader inside an optional G binder, which introduces late-bound lifetimes.
pure in_binder(st: Rs, kind: Body) -> Result[RP, RustError] {
  let count = optional_62(st, "G")?
  if count.v > MAX_BINDERS { return Err(invalid()) }
  var cur = {...count.st, bound: st.bound + count.v}
  var head = ""
  if count.v > 0 {
    var names: List[Str] = []
    for index in range(count.v) { names += [lifetime({...cur, bound: st.bound + index + 1}, 1)?] }
    head = "for<" + names.join(", ") + "> "
  }
  let found = read_body(kind, cur)?
  Ok(RP(st: {...found.st, bound: st.bound}, text: head + found.text))
}

pure read_type(st: Rs) -> Result[RP, RustError] {
  let inner = deeper(st)?
  let found = type_body(inner)?
  Ok(RP(st: {...found.st, depth: st.depth}, text: limited(found.text)?))
}

pure type_body(st: Rs) -> Result[RP, RustError] {
  var head = ""
  var cur = st
  if peek(cur) == "w" {
    head = "#[splat] "
    cur = advance(cur, 1)
  }
  let tag = next_tag(cur)?
  let basic = basic_type(tag.text)
  if basic != "" { return Ok(RP(st: tag.st, text: head + basic)) }
  let after = tag.st
  if tag.text in ["R", "Q"] {
    var text = "&"
    var at = after
    if peek(at) == "L" {
      let index = integer_62(advance(at, 1))?
      at = index.st
      if index.v != 0 { text += lifetime(st, index.v)? + " " }
    }
    if tag.text == "Q" { text += "mut " }
    let target = read_type(at)?
    return Ok(RP(st: target.st, text: head + text + target.text))
  }
  if tag.text in ["P", "O"] {
    let target = read_type(after)?
    return Ok(RP(st: target.st, text: head + "*" + (if tag.text == "O" { "mut " } else { "const " }) + target.text))
  }
  if tag.text in ["A", "S"] {
    let element = read_type(after)?
    if tag.text == "S" { return Ok(RP(st: element.st, text: head + "[" + element.text + "]")) }
    let size = read_const(element.st, true)?
    return Ok(RP(st: size.st, text: head + "[" + element.text + "; " + size.text + "]"))
  }
  if tag.text == "T" {
    let items = list(after, TypeItem, ", ")?
    return Ok(RP(st: items.st, text: head + "(" + items.text + (if items.count == 1 { "," } else { "" }) + ")"))
  }
  if tag.text == "F" {
    let found = in_binder(after, FunctionBody)?
    return Ok(RP(st: found.st, text: head + found.text))
  }
  if tag.text == "D" {
    let traits = in_binder(after, DynBody)?
    if peek(traits.st) != "L" { return Err(invalid()) }
    let index = integer_62(advance(traits.st, 1))?
    var text = "dyn " + traits.text
    if index.v != 0 { text += " + " + lifetime(index.st, index.v)? }
    return Ok(RP(st: index.st, text: head + text))
  }
  if tag.text == "B" {
    let back = backref(after)?
    let target = read_type(back.inner)?
    return Ok(RP(st: back.after, text: head + target.text))
  }
  if tag.text == "W" {
    let base = read_type(after)?
    let pattern = pattern_of(base.st)?
    return Ok(RP(st: pattern.st, text: head + base.text + " is " + pattern.text))
  }
  let found = read_path(cur, false)?
  Ok(RP(st: found.st, text: head + found.text))
}

pure function_pointer(st: Rs) -> Result[RP, RustError] {
  var cur = st
  var text = ""
  let is_unsafe = peek(cur) == "U"
  if is_unsafe { cur = advance(cur, 1) }
  var abi = ""
  if peek(cur) == "K" {
    cur = advance(cur, 1)
    if peek(cur) == "C" {
      abi = "C"
      cur = advance(cur, 1)
    } else {
      let name = ident(cur)?
      if name.ascii.is_empty() or !name.puny.is_empty() { return Err(invalid()) }
      abi = name.ascii.replace("_", with: "-")
      cur = name.st
    }
  }
  if is_unsafe { text += "unsafe " }
  if abi != "" { text += f"extern \"{abi}\" " }
  let params = list(cur, TypeItem, ", ")?
  text += "fn(" + params.text + ")"
  cur = params.st
  if peek(cur) == "u" { return Ok(RP(st: advance(cur, 1), text: text)) }
  let ret = read_type(cur)?
  Ok(RP(st: ret.st, text: text + " -> " + ret.text))
}

# What a list holds, and what a binder wraps: the reader to run.
enum Item { GenericArg, TypeItem, ConstValue, ConstField, DynTrait }
enum Body { FunctionBody, DynBody }

pure read_item(kind: Item, st: Rs) -> Result[RP, RustError] {
  match kind {
    GenericArg => generic_arg(st)
    TypeItem => read_type(st)
    ConstValue => read_const(st, true)
    ConstField => const_field(st)
    DynTrait => dyn_trait(st)
  }
}

pure read_body(kind: Body, st: Rs) -> Result[RP, RustError] {
  match kind {
    FunctionBody => function_pointer(st)
    DynBody => dyn_traits(st)
  }
}

pure dyn_traits(st: Rs) -> Result[RP, RustError] {
  let items = list(st, DynTrait, " + ")?
  Ok(RP(st: items.st, text: items.text))
}

type Open = {st: Rs, text: Str, open: Bool}

# A path whose <...> stays open, so that associated type bindings can follow the arguments.
pure path_open(st: Rs) -> Result[Open, RustError] {
  let inner = deeper(st)?
  if peek(inner) == "B" {
    let back = backref(advance(inner, 1))?
    let target = path_open(back.inner)?
    return Ok(Open(st: {...back.after, depth: st.depth}, text: target.text, open: target.open))
  }
  if peek(inner) == "I" {
    let base = read_path(advance(inner, 1), false)?
    let args = list(base.st, GenericArg, ", ")?
    return Ok(Open(st: {...args.st, depth: st.depth}, text: limited(base.text + "<" + args.text)?, open: true))
  }
  let plain = read_path(inner, false)?
  Ok(Open(st: {...plain.st, depth: st.depth}, text: plain.text, open: false))
}

pure dyn_trait(st: Rs) -> Result[RP, RustError] {
  let head = path_open(st)?
  var cur = head.st
  var text = head.text
  var open = head.open
  while peek(cur) == "p" {
    text += if open { ", " } else { "<" }
    open = true
    let name = ident(advance(cur, 1))?
    text += ident_text(name) + " = "
    if peek(name.st) == "K" {
      let value = read_const(advance(name.st, 1), false)?
      text += value.text
      cur = value.st
    } else {
      let value = read_type(name.st)?
      text += value.text
      cur = value.st
    }
  }
  Ok(RP(st: cur, text: limited(text + (if open { ">" } else { "" }))?))
}

pure pattern_of(st: Rs) -> Result[RP, RustError] {
  let tag = next_tag(st)?
  if tag.text == "R" {
    let low = read_const(tag.st, false)?
    let high = read_const(low.st, false)?
    return Ok(RP(st: high.st, text: low.text + "..=" + high.text))
  }
  if tag.text == "O" {
    let inner = deeper(tag.st)?
    let first = pattern_of(inner)?
    var cur = first.st
    var text = first.text
    while peek(cur) != "E" {
      if cur.i >= cur.n { return Err(invalid()) }
      let more = pattern_of(cur)?
      text += " | " + more.text
      cur = more.st
    }
    return Ok(RP(st: {...advance(cur, 1), depth: st.depth}, text: limited(text)?))
  }
  if tag.text == "N" { return Ok(RP(st: tag.st, text: "!null")) }
  Err(invalid())
}

# Lowercase hex digits up to the closing underscore.
pure hex_nibbles(st: Rs) -> Result[RP, RustError] {
  var at = st.i
  while at < st.n and st.s.byte_slice(at, 1) != "_" {
    let code = code_of(st.s.byte_slice(at, 1))
    if !(code >= 48 and code <= 57) and !(code >= 97 and code <= 102) { return Err(invalid()) }
    at += 1
  }
  if at >= st.n { return Err(invalid()) }
  Ok(RP(st: {...st, i: at + 1}, text: st.s.byte_slice(st.i, at - st.i)))
}

pure nibble(c: Str) -> Int {
  let code = code_of(c)
  if code >= 97 { code - 87 } else { code - 48 }
}

# The decimal value of at most 16 hex nibbles, leading zeros ignored; null when larger than 64 bits.
pure decimal_of(hex: Str) -> Str? {
  var digits: List[Int] = [0]
  var seen = false
  var count = 0
  for index in range(hex.byte_len()) {
    let value = nibble(hex.byte_slice(index, 1))
    if !seen and value == 0 { continue }
    seen = true
    count += 1
    if count > 16 { return null }
    var carry = value
    var next: List[Int] = []
    for digit in digits {
      let product = digit * 16 + carry
      next += [product % 10]
      carry = product / 10
    }
    while carry > 0 {
      next += [carry % 10]
      carry = carry / 10
    }
    digits = next
  }
  var text = ""
  for digit in digits { text = f"{digit}" + text }
  text
}

pure const_uint(st: Rs) -> Result[RP, RustError] {
  let hex = hex_nibbles(st)?
  let value = decimal_of(hex.text)
  Ok(RP(st: hex.st, text: if value == null { "0x" + hex.text } else { value }))
}

# Escapes as char::escape_debug does for the characters that matter in names.
pure escaped(point: Int, quote: Str) -> Str {
  if point == 0 { return "\\0" }
  if point == 9 { return "\\t" }
  if point == 10 { return "\\n" }
  if point == 13 { return "\\r" }
  if point == 92 { return "\\\\" }
  if point == 39 and quote == "'" { return "\\'" }
  if point == 34 and quote == "\"" { return "\\\"" }
  if point < 32 or (point >= 127 and point < 160) { return "\\u{" + hex_of(point) + "}" }
  utf8_of([point])
}

pure hex_of(value: Int) -> Str {
  if value == 0 { return "0" }
  let digits = "0123456789abcdef"
  var out = ""
  var rest = value
  while rest > 0 {
    out = digits.byte_slice(rest % 16, 1) + out
    rest = rest / 16
  }
  out
}

# Decodes UTF-8 pairs of nibbles into code points; null when the bytes are not valid UTF-8.
pure utf8_points(hex: Str) -> List[Int]? {
  if hex.byte_len() % 2 != 0 { return null }
  var data: List[Int] = []
  for index in range(hex.byte_len() / 2) { data += [nibble(hex.byte_slice(index * 2, 1)) * 16 + nibble(hex.byte_slice(index * 2 + 1, 1))] }
  var points: List[Int] = []
  var at = 0
  while at < data.len() {
    let first = data[at]
    var width = 1
    var point = first
    var least = 0
    if first >= 248 or (first >= 128 and first < 192) { return null }
    if first >= 240 {
      width = 4
      point = first - 240
      least = 65536
    } else if first >= 224 {
      width = 3
      point = first - 224
      least = 2048
    } else if first >= 192 {
      width = 2
      point = first - 192
      least = 128
    }
    if at + width > data.len() { return null }
    for offset in range(width - 1) {
      let follow = data[at + 1 + offset]
      if follow < 128 or follow >= 192 { return null }
      point = point * 64 + follow - 128
    }
    if width > 1 and point < least { return null }
    if point > 1114111 or (point >= 55296 and point <= 57343) { return null }
    points += [point]
    at += width
  }
  points
}

pure quoted(quote: Str, points: List[Int]) -> Str {
  var out = quote
  for point in points { out += escaped(point, quote) }
  out + quote
}

pure str_literal(st: Rs) -> Result[RP, RustError] {
  let hex = hex_nibbles(st)?
  let points = utf8_points(hex.text)
  if points == null { return Err(invalid()) }
  Ok(RP(st: hex.st, text: quoted("\"", points)))
}

pure read_const(st: Rs, in_value: Bool) -> Result[RP, RustError] {
  let tag = next_tag(st)?
  let inner = deeper(tag.st)?
  let found = const_body(inner, tag.text, in_value)?
  Ok(RP(st: {...found.st, depth: st.depth}, text: limited(found.text)?))
}

pure braced(in_value: Bool, text: Str) -> Str { if in_value { text } else { "{" + text + "}" } }

pure const_body(st: Rs, tag: Str, in_value: Bool) -> Result[RP, RustError] {
  if tag == "p" { return Ok(RP(st: st, text: "_")) }
  if tag in ["h", "t", "m", "y", "o", "j"] { return const_uint(st) }
  if tag in ["a", "s", "l", "x", "n", "i"] {
    if peek(st) == "n" {
      let value = const_uint(advance(st, 1))?
      return Ok(RP(st: value.st, text: "-" + value.text))
    }
    return const_uint(st)
  }
  if tag == "b" {
    let hex = hex_nibbles(st)?
    let value = decimal_of(hex.text)
    if value == "0" { return Ok(RP(st: hex.st, text: "false")) }
    if value == "1" { return Ok(RP(st: hex.st, text: "true")) }
    return Err(invalid())
  }
  if tag == "c" {
    let hex = hex_nibbles(st)?
    let value = decimal_of(hex.text)
    if value == null or value.byte_len() > 7 { return Err(invalid()) }
    let point = value.parse_int_decimal() ?? 0
    if point > 1114111 or (point >= 55296 and point <= 57343) { return Err(invalid()) }
    return Ok(RP(st: hex.st, text: quoted("'", [point])))
  }
  if tag == "e" {
    let literal = str_literal(st)?
    return Ok(RP(st: literal.st, text: braced(in_value, "*" + literal.text)))
  }
  if tag in ["R", "Q"] {
    if tag == "R" and peek(st) == "e" {
      return str_literal(advance(st, 1))
    }
    let target = read_const(st, true)?
    return Ok(RP(st: target.st, text: braced(in_value, "&" + (if tag == "Q" { "mut " } else { "" }) + target.text)))
  }
  if tag == "A" {
    let items = list(st, ConstValue, ", ")?
    return Ok(RP(st: items.st, text: braced(in_value, "[" + items.text + "]")))
  }
  if tag == "T" {
    let items = list(st, ConstValue, ", ")?
    return Ok(RP(st: items.st, text: braced(in_value, "(" + items.text + (if items.count == 1 { "," } else { "" }) + ")")))
  }
  if tag == "V" {
    let head = read_path(st, true)?
    let kind = next_tag(head.st)?
    if kind.text == "U" { return Ok(RP(st: kind.st, text: braced(in_value, head.text))) }
    if kind.text == "T" {
      let items = list(kind.st, ConstValue, ", ")?
      return Ok(RP(st: items.st, text: braced(in_value, head.text + "(" + items.text + ")")))
    }
    if kind.text == "S" {
      let items = list(kind.st, ConstField, ", ")?
      return Ok(RP(st: items.st, text: braced(in_value, head.text + " { " + items.text + " }")))
    }
    return Err(invalid())
  }
  if tag == "B" {
    let back = backref(st)?
    let target = read_const(back.inner, in_value)?
    return Ok(RP(st: back.after, text: target.text))
  }
  Err(invalid())
}

pure const_value(st: Rs) -> Result[RP, RustError] { read_const(st, true) }

pure const_field(st: Rs) -> Result[RP, RustError] {
  let dis = optional_62(st, "s")?
  let name = ident(dis.st)?
  let value = read_const(name.st, true)?
  Ok(RP(st: value.st, text: ident_text(name) + ": " + value.text))
}

# Legacy names: _ZN, then length-prefixed elements, then E.
type Legacy = {elements: List[Str], end: Int}

pure legacy_elements(name: Str) -> Result[Legacy, RustError] {
  if !name.starts_with("_ZN") or name.count_chars() != name.byte_len() { return Err(invalid()) }
  var at = 3
  let n = name.byte_len()
  var found: List[Str] = []
  while true {
    if at >= n { return Err(invalid()) }
    if name.byte_slice(at, 1) == "E" { return Ok(Legacy(elements: found, end: at + 1)) }
    if digit_10(name.byte_slice(at, 1)) < 0 { return Err(invalid()) }
    var size = 0
    while at < n and digit_10(name.byte_slice(at, 1)) >= 0 {
      size = size * 10 + digit_10(name.byte_slice(at, 1))
      if size > n { return Err(invalid()) }
      at += 1
    }
    if at + size > n { return Err(invalid()) }
    found += [name.byte_slice(at, size)]
    at += size
  }
  Err(invalid())
}

pure is_rust_hash(element: Str) -> Bool {
  if !element.starts_with("h") { return false }
  for index in range(element.byte_len() - 1) {
    let code = code_of(element.byte_slice(index + 1, 1))
    if !(code >= 48 and code <= 57) and !(code >= 97 and code <= 102) and !(code >= 65 and code <= 70) { return false }
  }
  true
}

# $LT$ and friends in a legacy element.
pure legacy_unescape(element: Str) -> Str {
  var rest = element
  var out = ""
  if rest.starts_with("_$") { rest = rest.byte_slice(1) }
  while !rest.is_empty() {
    let c = rest.byte_slice(0, 1)
    if c == "." {
      if rest.byte_len() > 1 and rest.byte_slice(1, 1) == "." {
        out += "::"
        rest = rest.byte_slice(2)
      } else {
        out += "."
        rest = rest.byte_slice(1)
      }
    } else if c == "$" {
      let tail = rest.byte_slice(1)
      let close = tail.find("$")
      if close == null { return out + rest }
      let escape = tail.byte_slice(0, close)
      let after = tail.byte_slice(close + 1)
      let mapped = legacy_escape(escape)
      if mapped == null { return out + rest }
      out += mapped
      rest = after
    } else {
      var end = 1
      while end < rest.byte_len() and rest.byte_slice(end, 1) not in ["$", "."] { end += 1 }
      out += rest.byte_slice(0, end)
      rest = rest.byte_slice(end)
    }
  }
  out
}

pure legacy_escape(escape: Str) -> Str? {
  match escape {
    "SP" => "@"
    "BP" => "*"
    "RF" => "&"
    "LT" => "<"
    "GT" => ">"
    "LP" => "("
    "RP" => ")"
    "C" => ","
    else => legacy_code_point(escape)
  }
}

pure legacy_code_point(escape: Str) -> Str? {
  if !escape.starts_with("u") or escape.byte_len() < 2 or escape.byte_len() > 9 { return null }
  var value = 0
  for index in range(escape.byte_len() - 1) {
    let code = code_of(escape.byte_slice(index + 1, 1))
    if !(code >= 48 and code <= 57) and !(code >= 97 and code <= 102) { return null }
    value = value * 16 + nibble(escape.byte_slice(index + 1, 1))
  }
  if value > 1114111 or (value >= 55296 and value <= 57343) or value < 32 or (value >= 127 and value < 160) { return null }
  utf8_of([value])
}

pure legacy_text(elements: List[Str]) -> Str {
  var parts: List[Str] = []
  for index, element in elements {
    if index + 1 == elements.len() and is_rust_hash(element) { break }
    parts += [legacy_unescape(element)]
  }
  parts.join("::")
}

# After a mangled name only .suffix words made of ASCII letters, digits and punctuation may remain.
pure symbol_like(text: Str) -> Bool {
  if !text.starts_with(".") { return false }
  for index in range(text.byte_len()) {
    let code = code_of(text.byte_slice(index, 1))
    if code < 33 or code > 126 { return false }
  }
  true
}

# Drops a ThinLTO .llvm.HEX suffix, as rustc-demangle does first.
pure without_llvm_suffix(name: Str) -> Str {
  let at = name.find(".llvm.")
  if at == null { return name }
  let tail = name.byte_slice(at + 6)
  for index in range(tail.byte_len()) {
    let code = code_of(tail.byte_slice(index, 1))
    if !(code >= 65 and code <= 70) and !(code >= 48 and code <= 57) and code != 64 { return name }
  }
  name.byte_slice(0, at)
}

pure demangle_legacy(name: Str) -> Result[Str, RustError] {
  let parsed = legacy_elements(name)?
  let rest = name.byte_slice(parsed.end)
  if !rest.is_empty() and !symbol_like(rest) { return Err(invalid()) }
  limited(legacy_text(parsed.elements) + rest)
}

pure demangle_v0(name: Str) -> Result[Str, RustError] {
  if !name.starts_with("_R") or name.byte_len() < 3 or name.count_chars() != name.byte_len() { return Err(invalid()) }
  let first = code_of(name.byte_slice(2, 1))
  if first < 65 or first > 90 { return Err(invalid()) }
  let start = Rs(s: name, n: name.byte_len(), i: 2, base: 2, depth: 0, bound: 0)
  let main = read_path(start, true)?
  var cur = main.st
  let code = code_of(peek(cur))
  if cur.i < cur.n and code >= 65 and code <= 90 { cur = read_path(cur, true)?.st }
  let rest = name.byte_slice(cur.i)
  if !rest.is_empty() and !symbol_like(rest) { return Err(invalid()) }
  limited(main.text + rest)
}

# The end of a legacy path _ZN<len><ident>...E at the start of name, as mold finds it.
pure legacy_path_end(name: Str) -> Int? {
  if !name.starts_with("_ZN") or name.count_chars() != name.byte_len() { return null }
  var at = 3
  let n = name.byte_len()
  while at < n {
    if name.byte_slice(at, 1) == "E" { return at + 1 }
    var size = 0
    var digits = 0
    while at < n and digit_10(name.byte_slice(at, 1)) >= 0 {
      size = size * 10 + digit_10(name.byte_slice(at, 1))
      if size > n { return null }
      digits += 1
      at += 1
    }
    if digits == 0 or size == 0 or at + size > n { return null }
    at += size
  }
  null
}

## Demangles a Rust symbol of either scheme. A legacy name followed by characters that are not part of the mangling
## keeps them, as in _ZN2ns7versionEv, which is ns::versionv.
export pure demangle_rust(symbol: Str) -> Result[Str, RustError] {
  let name = without_llvm_suffix(symbol)
  var attempt = demangle_v0(name)
  if attempt is Err(_) { attempt = demangle_legacy(name) }
  match attempt {
    Ok(text) => return Ok(text)
    Err(_) => ()
  }
  let end = legacy_path_end(name)
  if end == null { return Err(invalid()) }
  let head = demangle_legacy(name.byte_slice(0, end))?
  limited(head + name.byte_slice(end))
}

## True when symbol is a legacy Rust name: a _ZN path whose last element is rustc's hash, h and sixteen hex digits.
export pure is_legacy_rust(symbol: Str) -> Bool {
  match legacy_elements(without_llvm_suffix(symbol)) {
    Ok(parsed) => parsed.elements.len() > 1 and parsed.elements[parsed.elements.len() - 1].byte_len() == 17 and is_rust_hash(parsed.elements[parsed.elements.len() - 1])
    Err(_) => false
  }
}
