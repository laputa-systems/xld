##! Itanium C++ ABI names to the text GNU c++filt and the donor's cpp_demangle print.
##! A name this module does not read is an error, and the caller keeps the input.

const MAX_DEPTH = 256
const MAX_TEXT = 65536
const MAX_DIGITS = 9
const MAX_LITERAL = 40

## Why a name was not demangled. The caller keeps the original text.
export error CppError = Malformed(message: Str)

# How a type's declarator wraps it. A hole sits between l and r where a pointer or name goes.
enum Shape { Plain, Function, Array, Declarator, Returning, Pack }

# A type as text: l, then any declarator, then r. pack holds the elements of a template argument pack.
type Ty = {l: Str, r: Str, shape: Shape, pack: List[Str]}

# Parser state. subs and targs are the substitution and template argument tables.
# pidx selects an element of a pack while a pack expansion is re-read; pn reports the size of the pack it met, or -1.
type St = {s: Str, n: Int, i: Int, subs: List[Ty], targs: List[Ty], depth: Int, locked: Bool, args: Int, pidx: Int, pn: Int}

type PT = {st: St, ty: Ty}
type PS = {st: St, text: Str}
type PI = {st: St, v: Int}
type PA = {st: St, text: Str, args: List[Ty]}

# What a name parse found: its text, whether it ends in template arguments, and what a constructor would be called.
type Nm = {st: St, text: Str, tmpl: Bool, retless: Bool, last: Str, quals: Str}
type Un = {st: St, text: Str, last: Str, retless: Bool}

# Operator spellings, "code symbol". A symbol that starts with a letter is written with a space after operator.
const OPS = [
  "nw new", "na new[]", "dl delete", "da delete[]", "ps +", "ng -", "ad &", "de *", "co ~",
  "pl +", "mi -", "ml *", "dv /", "rm %", "an &", "or |", "eo ^", "aS =", "pL +=", "mI -=",
  "mL *=", "dV /=", "rM %=", "aN &=", "oR |=", "eO ^=", "ls <<", "rs >>", "lS <<=", "rS >>=",
  "eq ==", "ne !=", "lt <", "gt >", "le <=", "ge >=", "ss <=>", "nt !", "aa &&", "oo ||",
  "pp ++", "mm --", "cm ,", "pm ->*", "pt ->", "cl ()", "ix []", "qu ?"
]

const UNARY = ["ps", "ng", "ad", "de", "co", "nt", "pp", "mm"]
const BINARY = ["pl", "mi", "ml", "dv", "rm", "an", "or", "eo", "aS", "pL", "mI", "mL", "dV", "rM", "aN", "oR", "eO", "ls", "rs", "lS", "rS", "eq", "ne", "lt", "gt", "le", "ge", "ss", "aa", "oo", "cm", "pm"]

# Builtin types by mangled code.
const BUILTINS = [
  "v void", "w wchar_t", "b bool", "c char", "a signed char", "h unsigned char", "s short",
  "t unsigned short", "i int", "j unsigned int", "l long", "m unsigned long", "x long long",
  "y unsigned long long", "n __int128", "o unsigned __int128", "f float", "d double", "e long double",
  "g __float128", "z ...", "Dd decimal64", "De decimal128", "Df decimal32", "Dh half", "Di char32_t",
  "Ds char16_t", "Du char8_t", "Da auto", "Dc decltype(auto)", "Dn decltype(nullptr)"
]

# Integer literal suffixes GNU appends instead of casting.
const SUFFIXED = ["j u", "l l", "m ul", "x ll", "y ull"]

# The abbreviations after S. Empty when the letter is not one.
pure std_type(code: Str) -> Str {
  match code {
    "a" => "std::allocator"
    "b" => "std::basic_string"
    "s" => "std::string"
    "i" => "std::istream"
    "o" => "std::ostream"
    "d" => "std::iostream"
    else => ""
  }
}

# The same names when a member or constructor follows: the library's own class templates, written out.
pure std_prefix(code: Str) -> Str {
  match code {
    "s" => "std::basic_string<char, std::char_traits<char>, std::allocator<char> >"
    "i" => "std::basic_istream<char, std::char_traits<char> >"
    "o" => "std::basic_ostream<char, std::char_traits<char> >"
    "d" => "std::basic_iostream<char, std::char_traits<char> >"
    else => std_type(code)
  }
}

pure std_class(code: Str) -> Str {
  match code {
    "a" => "allocator"
    "b" => "basic_string"
    "s" => "basic_string"
    "i" => "basic_istream"
    "o" => "basic_ostream"
    "d" => "basic_iostream"
    else => ""
  }
}

# The value in a "code value" table, or null.
pure table_value(table: List[Str], code: Str) -> Str? {
  let key = code + " "
  for entry in table {
    if entry.starts_with(key) { return entry.byte_slice(key.byte_len()) }
  }
  null
}

pure bad() -> CppError { CppError.Malformed("not an Itanium name") }

pure plain(text: Str) -> Ty { Ty(l: text, r: "", shape: Plain, pack: []) }

pure show(ty: Ty) -> Str {
  match ty.shape {
    Plain => ty.l + ty.r
    Declarator => ty.l + ty.r
    Returning => ty.l + ty.r
    Pack => ty.l + ty.r
    else => ty.l + " " + ty.r
  }
}

pure peek(st: St) -> Str { if st.i >= st.n { "" } else { st.s.byte_slice(st.i, 1) } }

pure peek_at(st: St, ahead: Int) -> Str { if st.i + ahead >= st.n { "" } else { st.s.byte_slice(st.i + ahead, 1) } }

pure looking(st: St, text: Str) -> Bool {
  let width = text.byte_len()
  st.i + width <= st.n and st.s.byte_slice(st.i, width) == text
}

pure advance(st: St, count: Int) -> St { {...st, i: st.i + count} }

pure eat(st: St, text: Str) -> Result[St, CppError] {
  if looking(st, text) { Ok(advance(st, text.byte_len())) } else { Err(bad()) }
}

pure digit_of(c: Str) -> Int {
  if c.byte_len() != 1 { return -1 }
  let code = c.byte_at(0) ?? 0
  if code >= 48 and code <= 57 { code - 48 } else { -1 }
}

pure is_lower(c: Str) -> Bool {
  let code = c.byte_at(0) ?? 0
  code >= 97 and code <= 122
}

pure is_upper(c: Str) -> Bool {
  let code = c.byte_at(0) ?? 0
  code >= 65 and code <= 90
}

pure angle(items: List[Str]) -> Str {
  let body = items.join(", ")
  if body.ends_with(">") { "<" + body + " >" } else { "<" + body + ">" }
}

pure joined(items: List[Str]) -> Str {
  var kept: List[Str] = []
  for item in items {
    if !item.is_empty() { kept += [item] }
  }
  kept.join(", ")
}

pure reversed(items: List[Str]) -> List[Str] {
  var out: List[Str] = []
  for item in items { out = [item] + out }
  out
}

pure limited(text: Str) -> Result[Str, CppError] {
  if text.byte_len() > MAX_TEXT { Err(bad()) } else { Ok(text) }
}

pure push(st: St, ty: Ty) -> Result[St, CppError] {
  if ty.l.byte_len() + ty.r.byte_len() > MAX_TEXT or st.subs.len() > MAX_TEXT { return Err(bad()) }
  Ok({...st, subs: st.subs + [ty]})
}

pure deeper(st: St) -> Result[St, CppError] {
  if st.depth >= MAX_DEPTH { Err(bad()) } else { Ok({...st, depth: st.depth + 1}) }
}

# Declarator wrappers.
pure wrap(ty: Ty, mark: Str) -> Ty {
  if mark in ["&", "&&"] and ty.shape in [Plain, Declarator] {
    # A reference to a reference collapses: & wins over &&.
    if ty.l.ends_with("&&") { return if mark == "&" { {...ty, l: ty.l.byte_slice(0, ty.l.byte_len() - 1)} } else { ty } }
    if ty.l.ends_with("&") { return ty }
  }
  match ty.shape {
    Returning => Ty(l: ty.l + "(" + mark, r: ")" + ty.r, shape: Declarator, pack: [])
    Function => Ty(l: ty.l + " (" + mark, r: ")" + ty.r, shape: Declarator, pack: [])
    Array => Ty(l: ty.l + " (" + mark, r: ") " + ty.r, shape: Declarator, pack: [])
    Declarator => {...ty, l: ty.l + mark}
    else => plain(ty.l + ty.r + mark)
  }
}

pure qualified(ty: Ty, word: Str) -> Ty {
  match ty.shape {
    Function => {...ty, r: ty.r + " " + word}
    else => {...ty, l: ty.l + " " + word}
  }
}

pure number(st: St) -> Result[PI, CppError] {
  var at = st.i
  while at < st.n and digit_of(st.s.byte_slice(at, 1)) >= 0 {
    at += 1
    if at - st.i > MAX_DIGITS { return Err(bad()) }
  }
  if at == st.i { return Err(bad()) }
  Ok(PI(st: {...st, i: at}, v: st.s.byte_slice(st.i, at - st.i).parse_int_decimal() ?? 0))
}

# A signed number, `n` marking a minus.
pure signed(st: St) -> Result[PS, CppError] {
  let negative = peek(st) == "n"
  var at = if negative { st.i + 1 } else { st.i }
  let first = at
  while at < st.n and digit_of(st.s.byte_slice(at, 1)) >= 0 {
    at += 1
    if at - first > MAX_LITERAL { return Err(bad()) }
  }
  if at == first { return Err(bad()) }
  Ok(PS(st: {...st, i: at}, text: (if negative { "-" } else { "" }) + st.s.byte_slice(first, at - first)))
}

pure source_name(st: St) -> Result[PS, CppError] {
  let size = number(st)?
  if size.v == 0 or size.st.i + size.v > st.n { return Err(bad()) }
  let name = st.s.byte_slice(size.st.i, size.v)
  let text = if name.starts_with("_GLOBAL_") and name.byte_len() > 9 and name.byte_slice(9, 1) == "N" and name.byte_slice(8, 1) in ["_", ".", "$"] { "(anonymous namespace)" } else { name }
  Ok(PS(st: advance(size.st, size.v), text: text))
}

# The index named by S_, S0_ and so on; the letters after S are base 36 digits.
pure sequence(st: St) -> Result[PI, CppError] {
  var at = st.i
  var value = 0
  while at < st.n and st.s.byte_slice(at, 1) != "_" {
    let c = st.s.byte_slice(at, 1)
    let d = if digit_of(c) >= 0 { digit_of(c) } else if is_upper(c) { (c.byte_at(0) ?? 65) - 55 } else { return Err(bad()) }
    value = value * 36 + d
    at += 1
    if at - st.i > 6 { return Err(bad()) }
  }
  if at >= st.n { return Err(bad()) }
  Ok(PI(st: {...st, i: at + 1}, v: value))
}

# Abbreviations after S: St Sa Sb Ss Si So Sd and S_ S0_ references. Not a name by itself when St.
pure substitution(st: St) -> Result[PT, CppError] {
  let st = eat(st, "S")?
  let c = peek(st)
  if std_type(c) != "" {
    return Ok(PT(st: advance(st, 1), ty: plain(std_type(c))))
  }
  var index = 0
  var after = st
  if c == "_" {
    after = advance(st, 1)
  } else {
    let seq = sequence(st)?
    index = seq.v + 1
    after = seq.st
  }
  if index >= st.subs.len() { return Err(bad()) }
  Ok(PT(st: after, ty: st.subs[index]))
}

pure template_param(st: St) -> Result[PT, CppError] {
  let st = eat(st, "T")?
  var index = 0
  var after = st
  if peek(st) == "_" {
    after = advance(st, 1)
  } else {
    let seq = number(st)?
    let end = eat(seq.st, "_")?
    index = seq.v + 1
    after = end
  }
  if index >= st.targs.len() { return Err(bad()) }
  let target = st.targs[index]
  if target.shape != Pack { return Ok(PT(st: after, ty: target)) }
  if st.pidx >= 0 {
    if st.pidx >= target.pack.len() { return Err(bad()) }
    return Ok(PT(st: after, ty: plain(target.pack[st.pidx])))
  }
  Ok(PT(st: {...after, pn: target.pack.len()}, ty: target))
}

pure builtin(st: St) -> PT? {
  let c = peek(st)
  if c == "D" {
    if st.i + 2 > st.n { return null }
    let two = st.s.byte_slice(st.i, 2)
    let found = table_value(BUILTINS, two)
    if found != null { return PT(st: advance(st, 2), ty: plain(found)) }
    return null
  }
  let found = table_value(BUILTINS, c)
  if c != "" and found != null { return PT(st: advance(st, 1), ty: plain(found)) }
  null
}

# Reads types until a character that cannot start one. Used for parameters, lambda signatures and function types.
pure types_until(st: St, stops: List[Str]) -> Result[PA, CppError] {
  var cur = st
  var out: List[Ty] = []
  while cur.i < cur.n and peek(cur) not in stops {
    if peek(cur) in ["R", "O"] and peek_at(cur, 1) == "E" { break }
    let item = read_type(cur)?
    out += [item.ty]
    cur = item.st
  }
  Ok(PA(st: cur, text: "", args: out))
}

pure parameter_list(types: List[Ty]) -> Str {
  if types.len() == 1 and show(types[0]) == "void" { return "" }
  joined([show(ty) for ty in types])
}

pure function_type(st: St) -> Result[PT, CppError] {
  var cur = eat(st, "F")?
  if peek(cur) == "Y" { cur = advance(cur, 1) }
  let found = types_until(cur, ["E"])?
  if found.args.is_empty() { return Err(bad()) }
  cur = found.st
  var quals = ""
  if peek(cur) == "R" { quals = " &"; cur = advance(cur, 1) }
  if peek(cur) == "O" { quals = " &&"; cur = advance(cur, 1) }
  cur = eat(cur, "E")?
  let ret = found.args[0]
  let params = parameter_list(found.args[1..])
  if ret.shape == Declarator { return Ok(PT(st: cur, ty: Ty(l: ret.l, r: f"({params}){quals}" + ret.r, shape: Returning, pack: []))) }
  Ok(PT(st: cur, ty: Ty(l: show(ret), r: f"({params}){quals}", shape: Function, pack: [])))
}

pure array_type(st: St) -> Result[PT, CppError] {
  var cur = eat(st, "A")?
  var size = ""
  if peek(cur) == "_" {
    size = ""
  } else if digit_of(peek(cur)) >= 0 {
    let parsed = number(cur)?
    size = f"{parsed.v}"
    cur = parsed.st
  } else {
    let ex = expression(cur)?
    size = ex.ty.l
    cur = ex.st
  }
  cur = eat(cur, "_")?
  let element = read_type(cur)?
  let ty = match element.ty.shape {
    Declarator => Ty(l: element.ty.l, r: f"[{size}]" + element.ty.r, shape: Declarator, pack: [])
    Array => Ty(l: element.ty.l, r: f"[{size}]" + element.ty.r, shape: Array, pack: [])
    else => Ty(l: show(element.ty), r: f"[{size}]", shape: Array, pack: [])
  }
  Ok(PT(st: element.st, ty: ty))
}

pure member_pointer(st: St) -> Result[PT, CppError] {
  let cur = eat(st, "M")?
  let owner = read_type(cur)?
  let member = read_type(owner.st)?
  let cls = show(owner.ty)
  let ty = match member.ty.shape {
    Function => Ty(l: member.ty.l + " (" + cls + "::*", r: ")" + member.ty.r, shape: Declarator, pack: [])
    else => plain(show(member.ty) + " " + cls + "::*")
  }
  Ok(PT(st: member.st, ty: ty))
}


# Re-reads the type or expression at start once per element of the pack it uses; the first read finds the size.
pure expand(st: St, as_expression: Bool) -> Result[PT, CppError] {
  let outer_index = st.pidx
  let outer_size = st.pn
  let first = if as_expression { expression({...st, pidx: -1, pn: -1})? } else { read_type({...st, pidx: -1, pn: -1})? }
  let count = first.st.pn
  let after = {...first.st, pidx: outer_index, pn: outer_size}
  if count < 0 { return Ok(PT(st: after, ty: plain(show(first.ty) + "..."))) }
  var parts: List[Str] = []
  for index in range(count) {
    let again = {...st, pidx: index, pn: -1}
    let item = if as_expression { expression(again)? } else { read_type(again)? }
    parts += [show(item.ty)]
  }
  Ok(PT(st: after, ty: plain(limited(joined(parts))?)))
}

pure read_type(st: St) -> Result[PT, CppError] {
  let inner = deeper(st)?
  let result = type_body(inner)?
  Ok({...result, st: {...result.st, depth: st.depth}})
}

pure pushed(found: PT, ty: Ty) -> Result[PT, CppError] {
  Ok(PT(st: push(found.st, ty)?, ty: ty))
}

pure type_body(st: St) -> Result[PT, CppError] {
  let known = builtin(st)
  if known != null { return Ok(known) }
  let c = peek(st)
  let next = peek_at(st, 1)
  if c in ["r", "V", "K"] {
    var cur = st
    var marks: List[Str] = []
    while peek(cur) in ["r", "V", "K"] {
      marks += [peek(cur)]
      cur = advance(cur, 1)
    }
    let found = read_type(cur)?
    var ty = found.ty
    for mark in reversed(marks) {
      let word = if mark == "K" { "const" } else if mark == "V" { "volatile" } else { "restrict" }
      ty = qualified(ty, word)
    }
    return pushed(found, ty)
  }
  if c in ["P", "R", "O"] {
    let found = read_type(advance(st, 1))?
    let mark = if c == "P" { "*" } else if c == "R" { "&" } else { "&&" }
    return pushed(found, wrap(found.ty, mark))
  }
  if c == "F" {
    let found = function_type(st)?
    return pushed(found, found.ty)
  }
  if c == "A" {
    let found = array_type(st)?
    return pushed(found, found.ty)
  }
  if c == "M" {
    let found = member_pointer(st)?
    return pushed(found, found.ty)
  }
  if c == "T" {
    let param = template_param(st)?
    let kept = push(param.st, param.ty)?
    if peek(kept) != "I" { return Ok(PT(st: kept, ty: param.ty)) }
    let args = template_args(kept, false)?
    return pushed(PT(st: args.st, ty: param.ty), plain(join_args(show(param.ty), args.text)))
  }
  if c == "S" and next != "t" {
    let sub = substitution(st)?
    if peek(sub.st) != "I" { return Ok(sub) }
    let args = template_args(sub.st, false)?
    return pushed(PT(st: args.st, ty: sub.ty), plain(join_args(show(sub.ty), args.text)))
  }
  if c == "D" and next == "o" and peek_at(st, 2) == "F" {
    let found = function_type(advance(st, 2))?
    return pushed(found, {...found.ty, r: found.ty.r + " noexcept"})
  }
  if c == "D" and next == "p" {
    let found = expand(advance(st, 2), false)?
    return pushed(found, found.ty)
  }
  if c == "D" and next in ["t", "T"] {
    let found = expression(advance(st, 2))?
    let closed = eat(found.st, "E")?
    return pushed(PT(st: closed, ty: found.ty), plain(f"decltype ({found.ty.l})"))
  }
  if c == "D" and next == "v" {
    let size = number(advance(st, 2))?
    let split = eat(size.st, "_")?
    let found = read_type(split)?
    return pushed(found, plain(show(found.ty) + f" __vector({size.v})"))
  }
  if c == "D" and next == "F" {
    let size = number(advance(st, 2))?
    let tail = peek(size.st)
    if tail == "_" { return Ok(PT(st: advance(size.st, 1), ty: plain(f"_Float{size.v}"))) }
    if tail == "x" { return Ok(PT(st: advance(size.st, 1), ty: plain(f"_Float{size.v}x"))) }
    if tail == "b" and size.v == 16 { return Ok(PT(st: advance(size.st, 1), ty: plain("std::bfloat16_t"))) }
    return Err(bad())
  }
  if c in ["C", "G"] {
    let found = read_type(advance(st, 1))?
    return pushed(found, plain(show(found.ty) + (if c == "C" { " _Complex" } else { " _Imaginary" })))
  }
  if c == "u" {
    let vendor = source_name(advance(st, 1))?
    return pushed(PT(st: vendor.st, ty: plain("")), plain(vendor.text))
  }
  if c in ["N", "Z", "S"] or digit_of(c) >= 0 {
    let found = name(st)?
    return pushed(PT(st: found.st, ty: plain("")), plain(found.text))
  }
  Err(bad())
}

# Template arguments written after a name; a name ending in < gets a space before them.
pure join_args(text: Str, args: Str) -> Str {
  if text.ends_with("<") { text + " " + args } else { text + args }
}

pure template_arg(st: St) -> Result[PT, CppError] {
  let c = peek(st)
  if c == "L" { return primary(st) }
  if c == "X" {
    let found = expression(advance(st, 1))?
    let closed = eat(found.st, "E")?
    return Ok(PT(st: closed, ty: found.ty))
  }
  if c == "J" {
    var cur = advance(st, 1)
    var items: List[Str] = []
    while peek(cur) != "E" {
      if cur.i >= cur.n { return Err(bad()) }
      let item = template_arg(cur)?
      cur = item.st
      if item.ty.shape == Pack { items += item.ty.pack } else { items += [show(item.ty)] }
    }
    return Ok(PT(st: advance(cur, 1), ty: Ty(l: joined(items), r: "", shape: Pack, pack: items)))
  }
  read_type(st)
}

pure template_args(st: St, save: Bool) -> Result[PA, CppError] {
  var cur = eat(st, "I")?
  cur = {...cur, args: cur.args + 1}
  var items: List[Str] = []
  var found: List[Ty] = []
  while peek(cur) != "E" {
    if cur.i >= cur.n { return Err(bad()) }
    let item = template_arg(cur)?
    cur = item.st
    found += [item.ty]
    if item.ty.shape == Pack { items += item.ty.pack } else { items += [show(item.ty)] }
  }
  cur = {...cur, i: cur.i + 1, args: st.args}
  let kept = if save and !st.locked and st.args == 0 { {...cur, targs: found} } else { cur }
  Ok(PA(st: kept, text: limited(angle(items))?, args: found))
}

# A literal, or an external name, between L and E.
pure primary(st: St) -> Result[PT, CppError] {
  let cur = eat(st, "L")?
  if looking(cur, "_Z") {
    let enc = encoding(advance(cur, 2))?
    let closed = eat(enc.st, "E")?
    return Ok(PT(st: closed, ty: plain(enc.text)))
  }
  let kind = read_type(cur)?
  let named = show(kind.ty)
  var after = kind.st
  if peek(after) == "E" and named == "decltype(nullptr)" { return Ok(PT(st: advance(after, 1), ty: plain(named))) }
  var text = ""
  if named in ["float", "double", "long double", "__float128"] {
    var at = after.i
    while at < after.n and peek({...after, i: at}) != "E" { at += 1 }
    if at >= after.n { return Err(bad()) }
    text = f"({named})[" + after.s.byte_slice(after.i, at - after.i) + "]"
    after = {...after, i: at}
  } else {
    let value = signed(after)?
    after = value.st
    let code = st.s.byte_slice(cur.i, 1)
    if named == "bool" {
      text = if value.text == "0" { "false" } else { "true" }
    } else if named == "int" {
      text = value.text
    } else if table_value(SUFFIXED, code) != null and kind.st.i == cur.i + 1 {
      text = value.text + (table_value(SUFFIXED, code) ?? "")
    } else {
      text = f"({named}){value.text}"
    }
  }
  let closed = eat(after, "E")?
  Ok(PT(st: closed, ty: plain(text)))
}

pure operand(text: Str) -> Str { "(" + text + ")" }

pure expression(st: St) -> Result[PT, CppError] {
  let inner = deeper(st)?
  let result = expression_body(inner)?
  Ok({...result, st: {...result.st, depth: st.depth}})
}

pure expressions_until_end(st: St) -> Result[PA, CppError] {
  var cur = st
  var items: List[Str] = []
  while peek(cur) != "E" {
    if cur.i >= cur.n { return Err(bad()) }
    let item = expression(cur)?
    items += [item.ty.l]
    cur = item.st
  }
  Ok(PA(st: advance(cur, 1), text: joined(items), args: []))
}

pure expression_body(st: St) -> Result[PT, CppError] {
  let c = peek(st)
  if c == "L" { return primary(st) }
  if c == "T" { return template_param(st) }
  if digit_of(c) >= 0 {
    let found = source_name(st)?
    return Ok(PT(st: found.st, ty: plain(found.text)))
  }
  if st.i + 2 > st.n { return Err(bad()) }
  let code = st.s.byte_slice(st.i, 2)
  let after = advance(st, 2)
  if code == "fp" {
    var cur = after
    while peek(cur) in ["r", "V", "K"] { cur = advance(cur, 1) }
    var index = 1
    if peek(cur) != "_" {
      let parsed = number(cur)?
      index = parsed.v + 2
      cur = parsed.st
    }
    return Ok(PT(st: eat(cur, "_")?, ty: plain(f"{{parm#{index}}}")))
  }
  if code == "sr" {
    let scope = read_type(after)?
    let member = unqualified(scope.st, "")?
    var text = show(scope.ty) + "::" + member.text
    var cur = member.st
    if peek(cur) == "I" {
      let args = template_args(cur, false)?
      text = join_args(text, args.text)
      cur = args.st
    }
    return Ok(PT(st: cur, ty: plain(text)))
  }
  if code in ["dt", "pt"] {
    let base = expression(after)?
    let member = unqualified(base.st, "")?
    return Ok(PT(st: member.st, ty: plain(base.ty.l + (if code == "dt" { "." } else { "->" }) + member.text)))
  }
  if code == "cl" {
    let callee = expression(after)?
    let args = expressions_until_end(callee.st)?
    return Ok(PT(st: args.st, ty: plain(callee.ty.l + "(" + args.text + ")")))
  }
  if code == "cv" {
    let target = read_type(after)?
    let value = expression(target.st)?
    return Ok(PT(st: value.st, ty: plain("(" + show(target.ty) + ")" + operand(value.ty.l))))
  }
  if code in ["st", "at"] {
    let target = read_type(after)?
    return Ok(PT(st: target.st, ty: plain((if code == "st" { "sizeof (" } else { "alignof (" }) + show(target.ty) + ")")))
  }
  if code in ["sz", "az"] {
    let value = expression(after)?
    return Ok(PT(st: value.st, ty: plain((if code == "sz" { "sizeof (" } else { "alignof (" }) + value.ty.l + ")")))
  }
  if code == "sZ" {
    let pack = template_param({...after, pidx: -1})?
    return Ok(PT(st: {...pack.st, pn: st.pn}, ty: plain("sizeof...(" + show(pack.ty) + ")")))
  }
  if code == "sp" { return expand(after, true) }
  if code == "nx" {
    let value = expression(after)?
    return Ok(PT(st: value.st, ty: plain("noexcept (" + value.ty.l + ")")))
  }
  if code == "tw" {
    let value = expression(after)?
    return Ok(PT(st: value.st, ty: plain("throw " + value.ty.l)))
  }
  if code == "tr" { return Ok(PT(st: after, ty: plain("throw"))) }
  if code == "qu" {
    let test = expression(after)?
    let yes = expression(test.st)?
    let no = expression(yes.st)?
    return Ok(PT(st: no.st, ty: plain(operand(test.ty.l) + "?" + operand(yes.ty.l) + ":" + operand(no.ty.l))))
  }
  if code in UNARY {
    let value = expression(after)?
    let symbol = table_value(OPS, code) ?? ""
    if code == "ad" and value.ty.l.byte_len() > 0 and value.ty.l.find("(") == null { return Ok(PT(st: value.st, ty: plain(symbol + value.ty.l))) }
    return Ok(PT(st: value.st, ty: plain(symbol + operand(value.ty.l))))
  }
  if code in BINARY {
    let left = expression(after)?
    let right = expression(left.st)?
    let symbol = table_value(OPS, code) ?? ""
    return Ok(PT(st: right.st, ty: plain(operand(left.ty.l) + symbol + operand(right.ty.l))))
  }
  Err(bad())
}

# Names: nested, local, or unscoped with optional template arguments.
pure name(st: St) -> Result[Nm, CppError] {
  let inner = deeper(st)?
  let result = name_body(inner)?
  Ok({...result, st: {...result.st, depth: st.depth}})
}

pure name_body(st: St) -> Result[Nm, CppError] {
  let c = peek(st)
  if c == "N" { return nested(st) }
  if c == "Z" { return local(st) }
  if c == "S" and peek_at(st, 1) != "t" {
    let sub = substitution(st)?
    if peek(sub.st) != "I" { return Err(bad()) }
    let args = template_args(sub.st, true)?
    return Ok(Nm(st: args.st, text: join_args(show(sub.ty), args.text), tmpl: true, retless: false, last: "", quals: ""))
  }
  var cur = st
  var prefix = ""
  if looking(cur, "St") {
    prefix = "std::"
    cur = advance(cur, 2)
  }
  let found = unqualified(cur, "")?
  let text = prefix + found.text
  if peek(found.st) != "I" {
    return Ok(Nm(st: found.st, text: text, tmpl: false, retless: found.retless, last: found.last, quals: ""))
  }
  let listed = push(found.st, plain(text))?
  let args = template_args(listed, true)?
  Ok(Nm(st: args.st, text: join_args(text, args.text), tmpl: !found.retless, retless: found.retless, last: found.last, quals: ""))
}

pure skip_discriminator(st: St) -> Result[St, CppError] {
  if peek(st) != "_" { return Ok(st) }
  if peek_at(st, 1) == "_" {
    let parsed = number(advance(st, 2))?
    return eat(parsed.st, "_")
  }
  if digit_of(peek_at(st, 1)) >= 0 { return Ok(advance(st, 2)) }
  Ok(st)
}

pure local(st: St) -> Result[Nm, CppError] {
  let cur = eat(st, "Z")?
  let enc = encoding(cur)?
  let closed = eat(enc.st, "E")?
  if peek(closed) == "s" {
    let after = skip_discriminator(advance(closed, 1))?
    return Ok(Nm(st: after, text: enc.text + "::string literal", tmpl: false, retless: true, last: "", quals: ""))
  }
  let entity = name(closed)?
  let after = skip_discriminator(entity.st)?
  Ok({...entity, st: after, text: enc.text + "::" + entity.text})
}

pure quals_of(st: St) -> PS {
  var cur = st
  var words: List[Str] = []
  while peek(cur) in ["r", "V", "K"] {
    let mark = peek(cur)
    words += [if mark == "K" { "const" } else if mark == "V" { "volatile" } else { "restrict" }]
    cur = advance(cur, 1)
  }
  var text = ""
  for word in reversed(words) { text += " " + word }
  if peek(cur) == "R" {
    text += " &"
    cur = advance(cur, 1)
  } else if peek(cur) == "O" {
    text += " &&"
    cur = advance(cur, 1)
  }
  PS(st: cur, text: text)
}

pure nested(st: St) -> Result[Nm, CppError] {
  let quals = quals_of(advance(st, 1))
  var cur = quals.st
  var prefix = ""
  var last = ""
  var tmpl = false
  var retless = false
  var components = 0
  while peek(cur) != "E" {
    if cur.i >= cur.n { return Err(bad()) }
    let c = peek(cur)
    var reusable = false
    if looking(cur, "St") {
      prefix = if prefix.is_empty() { "std" } else { prefix + "::std" }
      cur = advance(cur, 2)
      reusable = true
    } else if c == "S" {
      let tag = peek_at(cur, 1)
      let sub = substitution(cur)?
      var text = show(sub.ty)
      if std_class(tag) != "" {
        # Libiberty writes the class out only where a constructor or destructor follows.
        if peek(sub.st) in ["C", "D"] { text = std_prefix(tag) }
        last = std_class(tag)
      }
      prefix = if prefix.is_empty() { text } else { prefix + "::" + text }
      cur = sub.st
      reusable = true
    } else if c == "I" {
      if components == 0 { return Err(bad()) }
      let args = template_args(cur, true)?
      prefix = join_args(prefix, args.text)
      tmpl = !retless
      cur = args.st
    } else if c == "T" {
      let param = template_param(cur)?
      prefix = if prefix.is_empty() { show(param.ty) } else { prefix + "::" + show(param.ty) }
      cur = push(param.st, param.ty)?
      reusable = true
    } else if c == "D" and next_is_decltype(cur) {
      let found = read_type(cur)?
      prefix = show(found.ty)
      cur = found.st
      reusable = true
    } else {
      let part = unqualified(cur, last)?
      prefix = if prefix.is_empty() { part.text } else { prefix + "::" + part.text }
      last = part.last
      tmpl = false
      retless = part.retless
      cur = part.st
    }
    components += 1
    if peek(cur) != "E" and !reusable { cur = push(cur, plain(prefix))? }
    if prefix.byte_len() > MAX_TEXT { return Err(bad()) }
  }
  if components == 0 { return Err(bad()) }
  Ok(Nm(st: advance(cur, 1), text: prefix, tmpl: tmpl, retless: retless, last: last, quals: quals.text))
}

pure next_is_decltype(st: St) -> Bool { peek_at(st, 1) in ["t", "T"] }

pure with_tags(st: St, text: Str) -> Result[PS, CppError] {
  var cur = st
  var out = text
  while peek(cur) == "B" {
    let tag = source_name(advance(cur, 1))?
    out += f"[abi:{tag.text}]"
    cur = tag.st
  }
  Ok(PS(st: cur, text: out))
}

pure unqualified(st: St, owner: Str) -> Result[Un, CppError] {
  let c = peek(st)
  let next = peek_at(st, 1)
  if digit_of(c) >= 0 {
    let found = source_name(st)?
    let tagged = with_tags(found.st, found.text)?
    return Ok(Un(st: tagged.st, text: tagged.text, last: found.text, retless: false))
  }
  if c == "L" or (c == "M" and (next == "U" or digit_of(next) >= 0)) { return unqualified(advance(st, 1), owner) }
  if c == "C" and (digit_of(next) >= 0 or next == "I") {
    if owner.is_empty() { return Err(bad()) }
    var cur = advance(st, 2)
    if next == "I" {
      cur = advance(cur, 1)
      cur = read_type(cur)?.st
    }
    let tagged = with_tags(cur, owner)?
    return Ok(Un(st: tagged.st, text: tagged.text, last: owner, retless: true))
  }
  if c == "D" and digit_of(next) >= 0 {
    if owner.is_empty() { return Err(bad()) }
    let tagged = with_tags(advance(st, 2), "~" + owner)?
    return Ok(Un(st: tagged.st, text: tagged.text, last: owner, retless: true))
  }
  if c == "U" and next == "t" {
    var cur = advance(st, 2)
    var index = 1
    if peek(cur) != "_" {
      let parsed = number(cur)?
      index = parsed.v + 2
      cur = parsed.st
    }
    cur = eat(cur, "_")?
    return Ok(Un(st: cur, text: f"{{unnamed type#{index}}}", last: "", retless: false))
  }
  if c == "U" and next == "l" {
    let found = types_until(advance(st, 2), ["E"])?
    var cur = eat(found.st, "E")?
    var index = 1
    if peek(cur) != "_" {
      let parsed = number(cur)?
      index = parsed.v + 2
      cur = parsed.st
    }
    cur = eat(cur, "_")?
    return Ok(Un(st: cur, text: f"{{lambda({parameter_list(found.args)})#{index}}}", last: "", retless: false))
  }
  if c == "D" and next == "C" {
    var cur = advance(st, 2)
    var names: List[Str] = []
    while peek(cur) != "E" {
      let found = source_name(cur)?
      names += [found.text]
      cur = found.st
    }
    return Ok(Un(st: advance(cur, 1), text: "[" + names.join(", ") + "]", last: "", retless: false))
  }
  if is_lower(c) and next != "" {
    let code = c + next
    let after = advance(st, 2)
    if code == "cv" {
      let target = read_type(after)?
      let tagged = with_tags(target.st, "operator " + show(target.ty))?
      return Ok(Un(st: tagged.st, text: tagged.text, last: "", retless: true))
    }
    if code == "li" {
      let found = source_name(after)?
      return Ok(Un(st: found.st, text: "operator\"\" " + found.text, last: "", retless: false))
    }
    if c == "v" and digit_of(next) >= 0 {
      let found = source_name(after)?
      return Ok(Un(st: found.st, text: "operator " + found.text, last: "", retless: false))
    }
    let known = table_value(OPS, code)
    if known != null {
      let symbol = known
      let spaced = if is_lower(symbol.byte_slice(0, 1)) { " " } else { "" }
      let tagged = with_tags(after, "operator" + spaced + symbol)?
      return Ok(Un(st: tagged.st, text: tagged.text, last: "", retless: false))
    }
  }
  Err(bad())
}

# h <offset> _ or v <offset> _ <offset> _, as written before a thunk's target.
pure call_offset(st: St) -> Result[St, CppError] {
  let kind = peek(st)
  let first = signed(advance(st, 1))?
  let closed = eat(first.st, "_")?
  if kind == "h" { return Ok(closed) }
  if kind != "v" { return Err(bad()) }
  let second = signed(closed)?
  eat(second.st, "_")
}

# What follows T or G at the start of an encoding.
pure special(st: St) -> Result[PS, CppError] {
  if st.i + 2 > st.n { return Err(bad()) }
  let code = st.s.byte_slice(st.i, 2)
  let after = advance(st, 2)
  if code in ["TV", "TT", "TI", "TS"] {
    let found = read_type(after)?
    let lead = if code == "TV" { "vtable for " } else if code == "TT" { "VTT for " } else if code == "TI" { "typeinfo for " } else { "typeinfo name for " }
    return Ok(PS(st: found.st, text: lead + show(found.ty)))
  }
  if code in ["GV", "TH", "TW"] {
    let found = name(after)?
    let lead = if code == "GV" { "guard variable for " } else if code == "TH" { "TLS init function for " } else { "TLS wrapper function for " }
    return Ok(PS(st: found.st, text: lead + found.text))
  }
  if code == "GR" {
    let found = name(after)?
    var cur = found.st
    var index = 0
    if peek(cur) != "_" {
      let seq = sequence(cur)?
      index = seq.v + 1
      cur = seq.st
    } else {
      cur = advance(cur, 1)
    }
    return Ok(PS(st: cur, text: f"reference temporary #{index} for " + found.text))
  }
  if code in ["Th", "Tv", "Tc"] {
    var cur = after
    if code == "Tc" {
      cur = call_offset(call_offset(cur)?)?
    } else {
      cur = call_offset(advance(cur, -1))?
    }
    let target = encoding(cur)?
    let lead = if code == "Th" { "non-virtual thunk to " } else if code == "Tv" { "virtual thunk to " } else { "covariant return thunk to " }
    return Ok(PS(st: target.st, text: lead + target.text))
  }
  if code == "TC" {
    let outer = read_type(after)?
    let offset = signed(outer.st)?
    let split = eat(offset.st, "_")?
    let inner = read_type(split)?
    return Ok(PS(st: inner.st, text: "construction vtable for " + show(inner.ty) + "-in-" + show(outer.ty)))
  }
  if looking(st, "GTt") {
    let target = encoding(advance(st, 3))?
    return Ok(PS(st: target.st, text: "transaction clone for " + target.text))
  }
  if looking(st, "GTn") {
    let target = encoding(advance(st, 3))?
    return Ok(PS(st: target.st, text: "non-transaction clone for " + target.text))
  }
  Err(bad())
}

pure encoding(st: St) -> Result[PS, CppError] {
  let inner = deeper(st)?
  let result = encoding_body({...inner, targs: [], locked: false})?
  Ok(PS(st: {...result.st, depth: st.depth, targs: st.targs, locked: st.locked}, text: result.text))
}

pure encoding_body(st: St) -> Result[PS, CppError] {
  if peek(st) in ["T", "G"] { return special(st) }
  let found = name(st)?
  let after = {...found.st, locked: true}
  let c = peek(after)
  if after.i >= after.n or c == "E" or c == "." { return Ok(PS(st: after, text: found.text)) }
  let listed = types_until(after, ["E", "."])?
  var types = listed.args
  if types.is_empty() { return Err(bad()) }
  if found.tmpl {
    if types.len() < 2 { return Err(bad()) }
    let ret = types[0]
    types = types[1..]
    let call = found.text + "(" + parameter_list(types) + ")" + found.quals
    let text = match ret.shape {
      Declarator => ret.l + call + ret.r
      else => show(ret) + " " + call
    }
    return Ok(PS(st: listed.st, text: limited(text)?))
  }
  Ok(PS(st: listed.st, text: limited(found.text + "(" + parameter_list(types) + ")" + found.quals)?))
}

# Clone suffixes such as .constprop.0 that compilers append to a symbol.
pure clones(text: Str) -> Result[Str, CppError] {
  var out = ""
  var at = 0
  let n = text.byte_len()
  while at < n {
    if text.byte_slice(at, 1) != "." { return Err(bad()) }
    var end = at + 1
    while end < n and (is_lower(text.byte_slice(end, 1)) or text.byte_slice(end, 1) == "_") { end += 1 }
    if end == at + 1 { return Err(bad()) }
    var more = true
    while more and end < n {
      let mark = text.byte_slice(end, 1)
      var digits = end + 1
      while digits < n and digit_of(text.byte_slice(digits, 1)) >= 0 { digits += 1 }
      if (mark == "." or mark == "_") and digits > end + 1 { end = digits } else { more = false }
    }
    out += " [clone " + text.byte_slice(at, end - at) + "]"
    at = end
  }
  Ok(out)
}

## Demangles an Itanium C++ symbol, or says why it cannot.
export pure demangle_cpp(symbol: Str) -> Result[Str, CppError] {
  if !symbol.starts_with("_Z") or symbol.count_chars() != symbol.byte_len() { return Err(bad()) }
  let start = St(s: symbol, n: symbol.byte_len(), i: 2, subs: [], targs: [], depth: 0, locked: false, args: 0, pidx: -1, pn: -1)
  let found = encoding(start)?
  let suffix = clones(symbol.byte_slice(found.st.i))?
  limited(found.text + suffix)
}
