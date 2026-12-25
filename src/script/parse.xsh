##! Parses a linker script into typed commands. It does not apply them: no file is opened, no symbol
##! defined, no option checked. What the donor refuses, and what it never supported, is refused by name.
##! Every error is `NAME:LINE: message`.

use src.contracts.failure
use src.script.expr
use src.script.tokens

## Where a file named by INPUT or GROUP is looked for. The donor reads `=NAME` as relative to the
## sysroot and `-lNAME` as a library search; anything else is a path.
export enum Source { File(Str), Sysroot(Str), Library(Str) }

## One file of INPUT or GROUP. `as_needed` is true inside AS_NEEDED( ).
export type Member = {source: Source, as_needed: Bool, line: Int}

## The right side of `NAME = VALUE;`. The donor treats only one word there, as another symbol's name.
export enum Value { Number(Int), Symbol(Str) }

## One command of a script. (`Command` and `Group` are built-in type names in XSH, hence the names.)
##
## - `INPUT(...)` and `GROUP(...)` list members. The donor does not treat a group differently from INPUT.
## - `PROVIDE(NAME = EXPR)` and `PROVIDE_HIDDEN(NAME = EXPR)`: the flag is true for the hidden form.
## - `VERSION { ... }` holds the text between the braces, led by one newline for each line before it, so that
##   a parser of version scripts reports the line numbers of the script.
export enum Directive {
  OutputFormat(List[Str]),
  OutputArch(Str),
  Output(Str),
  Entry(Str),
  SearchDir(Str),
  Extern(List[Str]),
  Input(List[Member]),
  InputGroup(List[Member]),
  Provide(Str, expr.Expr, Bool),
  Assign(Str, Value),
  Version(Str)
}

## A command and the line its keyword is on.
export type Located = {command: Directive, line: Int}

type Step = {command: Directive, at: Int}
type Named = {name: Str, at: Int}
type Words = {words: List[Str], at: Int}
type Listed = {members: List[Member], at: Int}

# Commands of GNU ld that the donor does not support either. A script using one is refused by its name.
const REFUSED = ["SECTIONS", "MEMORY", "PHDRS", "INCLUDE", "ASSERT", "TARGET", "STARTUP", "NOCROSSREFS", "NOCROSSREFS_TO", "INSERT", "REGION_ALIAS", "HIDDEN", "FORCE_COMMON_ALLOCATION", "INHIBIT_COMMON_ALLOCATION", "FORCE_GROUP_ALLOCATION", "LD_FEATURE"]

# A word that can stand for a name: not punctuation and not empty.
pure name_at(script: tokens.Script, at: Int, what: Str) -> Result[tokens.Token, failure.LinkError] {
  if at >= script.tokens.len() { return Err(tokens.fail_at(script, at, f"expected {what}, but got EOF")) }
  let token = script.tokens[at]
  if token.punct or token.value == "" { return Err(tokens.fail_at(script, at, f"expected {what}")) }
  Ok(token)
}

# `( NAME )` after a keyword at `at`.
pure one_name(script: tokens.Script, at: Int, what: Str) -> Result[Named, failure.LinkError] {
  let open = tokens.expect(script, at + 1, "(")?
  let token = name_at(script, open, what)?
  let close = tokens.expect(script, open + 1, ")")?
  Ok(Named(name: token.value, at: close))
}

# `( WORD ... )` after a keyword at `at`, as far as the closing parenthesis. Commas are allowed only when `commas`.
pure word_list(script: tokens.Script, at: Int, commas: Bool) -> Result[Words, failure.LinkError] {
  var open = tokens.expect(script, at + 1, "(")?
  var words: List[Str] = []
  while true {
    let text = tokens.text_at(script, open)
    if text == null { return Err(tokens.fail_at(script, open, "expected ')', but got EOF")) }
    if text == ")" { break }
    if text == "," and commas {
      open += 1
      continue
    }
    words += [name_at(script, open, "a name")?.value]
    open += 1
  }
  Ok(Words(words: words, at: open + 1))
}

pure member(script: tokens.Script, at: Int, as_needed: Bool) -> Result[Member, failure.LinkError] {
  let token = name_at(script, at, "a file name")?
  let value = token.value
  let sysroot = value.starts_with("=")
  let library = !sysroot and value.starts_with("-l")
  let name = if sysroot { value[1..] } else if library { value[2..] } else { value }
  if name == "" { return Err(tokens.fail_at(script, at, "expected a file name")) }
  let source = if sysroot { Sysroot(name) } else if library { Library(name) } else { File(name) }
  Ok(Member(source: source, as_needed: as_needed, line: token.line))
}

# `( FILE ... )` with nested AS_NEEDED( ... ), after a keyword at `at`.
pure members(script: tokens.Script, at: Int) -> Result[Listed, failure.LinkError] {
  var next = tokens.expect(script, at + 1, "(")?
  var found: List[Member] = []
  var nesting = 0
  while true {
    let text = tokens.text_at(script, next)
    if text == null { return Err(tokens.fail_at(script, next, "expected ')', but got EOF")) }
    if text == ")" {
      next += 1
      if nesting == 0 { break }
      nesting -= 1
    } else if text == "AS_NEEDED" {
      next = tokens.expect(script, next + 1, "(")?
      nesting += 1
    } else {
      found += [member(script, next, nesting > 0)?]
      next += 1
    }
  }
  Ok(Listed(members: found, at: next))
}

# `PROVIDE ( NAME = EXPR )` after a keyword at `at`.
pure provide(script: tokens.Script, at: Int, hidden: Bool) -> Result[Step, failure.LinkError] {
  let open = tokens.expect(script, at + 1, "(")?
  if open >= script.tokens.len() { return Err(tokens.fail_at(script, open, "expected symbol name, but got EOF")) }
  let name = script.tokens[open]
  if name.punct or name.text == "=" or name.value == "" { return Err(tokens.fail_at(script, open, "expected symbol name")) }
  let equals = tokens.expect(script, open + 1, "=")?
  let value = expr.expression(script, equals, 0)?
  let close = tokens.expect(script, value.at, ")")?
  Ok(Step(command: Provide(name.value, value.value, hidden), at: close))
}

# `VERSION { ... }`: the text between the matching braces.
pure version(script: tokens.Script, at: Int) -> Result[Step, failure.LinkError] {
  let open = tokens.expect(script, at + 1, "{")?
  var next = open
  var nesting = 1
  while nesting > 0 {
    let text = tokens.text_at(script, next)
    if text == null { return Err(tokens.fail_at(script, next, "expected '}', but got EOF")) }
    if text == "{" { nesting += 1 }
    if text == "}" { nesting -= 1 }
    next += 1
  }
  let first = script.tokens[open - 1]
  let last = script.tokens[next - 1]
  match script.source[first.end..last.start].utf8() {
    Ok(body) => {
      let lead = match "\n".repeat(first.line - 1) {
        Ok(text) => text
        Err(_) => ""
      }
      Ok(Step(command: Version(lead + body), at: next))
    }
    Err(_) => Err(tokens.refuse(script.name, first.line, "a script token that is not UTF-8"))
  }
}

# `NAME = WORD ;` where the donor takes the word as another symbol.
pure assignment(script: tokens.Script, at: Int) -> Result[Step?, failure.LinkError] {
  let name = script.tokens[at]
  if tokens.text_at(script, at + 1) != "=" or tokens.text_at(script, at + 3) != ";" or name.punct { return Ok(null) }
  if name.text == "." { return Err(tokens.refuse(script.name, name.line, "assignment to the location counter")) }
  let word = script.tokens[at + 2]
  if word.punct { return Ok(null) }
  let number = expr.number(word.text)
  let value = if number == null { Symbol(word.value) } else { Number(number) }
  Ok(Step(command: Assign(name.value, value), at: at + 4))
}

pure statement(script: tokens.Script, at: Int) -> Result[Step, failure.LinkError] {
  let token = script.tokens[at]
  match token.text {
    "OUTPUT_FORMAT" => {
      let list = word_list(script, at, true)?
      Ok(Step(command: OutputFormat(list.words), at: list.at))
    }
    "OUTPUT_ARCH" => {
      let named = one_name(script, at, "an architecture")?
      Ok(Step(command: OutputArch(named.name), at: named.at))
    }
    "OUTPUT" => {
      let named = one_name(script, at, "a file name")?
      Ok(Step(command: Output(named.name), at: named.at))
    }
    "ENTRY" => {
      let named = one_name(script, at, "a symbol name")?
      Ok(Step(command: Entry(named.name), at: named.at))
    }
    "SEARCH_DIR" => {
      let named = one_name(script, at, "a directory")?
      Ok(Step(command: SearchDir(named.name), at: named.at))
    }
    "EXTERN" => {
      let list = word_list(script, at, false)?
      Ok(Step(command: Extern(list.words), at: list.at))
    }
    "INPUT" => {
      let list = members(script, at)?
      Ok(Step(command: Input(list.members), at: list.at))
    }
    "GROUP" => {
      let list = members(script, at)?
      Ok(Step(command: InputGroup(list.members), at: list.at))
    }
    "PROVIDE" => provide(script, at, false)
    "PROVIDE_HIDDEN" => provide(script, at, true)
    "VERSION" => version(script, at)
    else => {
      if token.text in REFUSED { return Err(tokens.refuse(script.name, token.line, token.text)) }
      let assigned = assignment(script, at)?
      if assigned == null { return Err(tokens.fail_at(script, at, f"unknown linker script token {token.text}")) }
      Ok(assigned)
    }
  }
}

## Parses the script `name` with contents `data`. `;` between commands is allowed and dropped.
export pure parse(name: Str, data: Bytes) -> Result[List[Located], failure.LinkError] {
  let script = tokens.tokenize(name, data)?
  var found: List[Located] = []
  var at = 0
  while at < script.tokens.len() {
    if script.tokens[at].text == ";" {
      at += 1
    } else {
      let step = statement(script, at)?
      found += [Located(command: step.command, line: script.tokens[at].line)]
      at = step.at
    }
  }
  Ok(found)
}
