##! Version scripts and dynamic lists, read as the donor's elf/linker_script.rs reads them
##! (tokenize, read_version_script, read_version_script_commands, read_dynamic_list_commands, unquote_pattern).

use src.contracts.failure
use src.version.pattern

## One word of a script. A quoted name keeps its quotes.
export type Word = {text: Str, line: Int}

## A symbol pattern. text is what the matcher reads: a quoted name has its wildcards and backslashes escaped.
## cpp is true inside `extern "C++" { }`, where the pattern is matched against demangled names.
## seq grows with the pattern's place in the file and orders patterns of one version.
export type Pattern = {text: Str, cpp: Bool, seq: Int}

## One version node. The anonymous node `{ ... };` has the empty name. parents is empty or holds the name after `}`.
export type Version = {name: Str, parents: List[Str], global: List[Pattern], local: List[Pattern]}

## Where a parse of version nodes stopped. next is the index of the first word it did not read.
export type Parsed = {versions: List[Version], next: Int}

type Block = {global: List[Pattern], local: List[Pattern], next: Int}
type Stripped = {rest: Str, global: Bool}
type Entries = {entries: List[Pattern], next: Int}

pure fault(source: Str, line: Int, problem: Str) -> failure.LinkError {
  failure.LinkError.Malformed(input: source, message: f"{source}:{line}: {problem}")
}

pure expected(source: Str, words: List[Word], at: Int, wanted: Str) -> failure.LinkError {
  if at >= words.len() {
    failure.LinkError.Malformed(input: source, message: f"{source}: expected '{wanted}', but got EOF")
  } else {
    fault(source, words[at].line, f"expected '{wanted}'")
  }
}

pure is_space(byte: Int) -> Bool {
  byte == 32 or (byte >= 9 and byte <= 13)
}

# Bytes that continue a word: ASCII letters and digits, bytes of 128 and up, and _ . $ / \ ~ = + [ ] * ? - ! ^ :
pure is_word(byte: Int) -> Bool {
  byte >= 128 or (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or byte in [95, 46, 36, 47, 92, 126, 61, 43, 91, 93, 42, 63, 45, 33, 94, 58]
}

## Splits a script into words. A `#` comment runs to the end of the line, `/* */` comments do not nest, and a
## `"` string runs to the next `"`.
export pure tokenize(source: Str, text: Str) -> Result[List[Word], failure.LinkError] {
  var words: List[Word] = []
  let size = text.byte_len()
  var at = 0
  var line = 1
  while at < size {
    let byte = text.byte_at(at) ?? 0
    let after = text.byte_at(at + 1) ?? 0
    if is_space(byte) {
      if byte == 10 { line += 1 }
      at += 1
    } else if byte == 47 and after == 42 {
      let start_line = line
      var cursor = at + 2
      var closed = false
      while cursor < size and !closed {
        let inner = text.byte_at(cursor) ?? 0
        if inner == 42 and (text.byte_at(cursor + 1) ?? 0) == 47 {
          closed = true
          cursor += 2
        } else {
          if inner == 10 { line += 1 }
          cursor += 1
        }
      }
      if !closed { return Err(fault(source, start_line, "unclosed comment")) }
      at = cursor
    } else if byte == 35 {
      while at < size and (text.byte_at(at) ?? 0) != 10 { at += 1 }
    } else if byte == 34 {
      let start_line = line
      var cursor = at + 1
      while cursor < size and (text.byte_at(cursor) ?? 0) != 34 {
        if (text.byte_at(cursor) ?? 0) == 10 { line += 1 }
        cursor += 1
      }
      if cursor >= size { return Err(fault(source, start_line, "unclosed string literal")) }
      words += [Word(text: text.byte_slice(at, cursor + 1 - at), line: start_line)]
      at = cursor + 1
    } else if is_word(byte) {
      var cursor = at + 1
      while cursor < size and is_word(text.byte_at(cursor) ?? 0) { cursor += 1 }
      words += [Word(text: text.byte_slice(at, cursor - at), line: line)]
      at = cursor
    } else {
      words += [Word(text: text.byte_slice(at, 1), line: line)]
      at += 1
    }
  }
  Ok(words)
}

pure unquote(word: Str) -> Str {
  let inner = word.byte_slice(1)
  if inner.ends_with("\"") { inner.byte_slice(0, inner.byte_len() - 1) } else { inner }
}

# A quoted name is literal, so only the matcher sees it escaped; an exact lookup needs the name as written.
pure pattern_text(word: Str, cpp: Bool) -> Str {
  if !word.starts_with("\"") { return word }
  let inner = unquote(word)
  if pattern.has_wildcard(inner) or (cpp and inner.find("\\") != null) { pattern.escape(inner) } else { inner }
}

pure word_is(words: List[Word], at: Int, text: Str) -> Bool {
  at < words.len() and words[at].text == text
}

pure skip(source: Str, words: List[Word], at: Int, wanted: Str) -> Result[Int, failure.LinkError] {
  if word_is(words, at, wanted) { Ok(at + 1) } else { Err(expected(source, words, at, wanted)) }
}

# How many words the label `global:` or `local:` takes at `at`, in either spelling, else 0.
pure label_width(words: List[Word], at: Int, label: Str) -> Int {
  if word_is(words, at, label + ":") {
    1
  } else if word_is(words, at, label) and word_is(words, at + 1, ":") {
    2
  } else {
    0
  }
}

# Strips attached labels, as in `local:*`. Returns the rest of the word and whether the last label was `global:`.
pure strip_labels(text: Str, was_global: Bool) -> Stripped {
  var rest = text
  var global = was_global
  var again = true
  while again {
    if rest.starts_with("global:") {
      global = true
      rest = rest.byte_slice(7)
    } else if rest.starts_with("local:") {
      global = false
      rest = rest.byte_slice(6)
    } else {
      again = false
    }
  }
  Stripped(rest: rest, global: global)
}

# The commands up to the `}` that closes the block, which is left unread.
pure read_commands(source: Str, words: List[Word], start: Int, first_global: Bool, cpp: Bool) -> Result[Block, failure.LinkError] {
  var at = start
  var is_global = first_global
  var global: List[Pattern] = []
  var local: List[Pattern] = []
  while at < words.len() and words[at].text != "}" {
    let to_global = label_width(words, at, "global")
    let to_local = label_width(words, at, "local")
    if to_global > 0 {
      is_global = true
      at += to_global
      continue
    }
    if to_local > 0 {
      is_global = false
      at += to_local
      continue
    }
    let stripped = strip_labels(words[at].text, is_global)
    is_global = stripped.global
    if stripped.rest.is_empty() {
      at += 1
      continue
    }
    if stripped.rest == "extern" {
      at += 1
      let inner_cpp = !word_is(words, at, "\"C\"")
      at = skip(source, words, at, if inner_cpp { "\"C++\"" } else { "\"C\"" })?
      at = skip(source, words, at, "{")?
      let inner = read_commands(source, words, at, is_global, inner_cpp)?
      global += inner.global
      local += inner.local
      at = skip(source, words, inner.next, "}")?
      at = skip(source, words, at, ";")?
      continue
    }
    let entry = Pattern(text: pattern_text(stripped.rest, cpp), cpp: cpp, seq: at)
    if is_global { global += [entry] } else { local += [entry] }
    at += 1
    if word_is(words, at, "}") { break }
    at = skip(source, words, at, ";")?
  }
  Ok(Block(global: global, local: local, next: at))
}

## Reads version nodes from `start` until a `}` or the end. Several nodes, or an anonymous node beside another, fail.
export pure parse_versions(source: Str, words: List[Word], start: Int) -> Result[Parsed, failure.LinkError] {
  var versions: List[Version] = []
  var anonymous = false
  var at = start
  while at < words.len() and words[at].text != "}" {
    var name = ""
    if words[at].text == "{" {
      anonymous = true
    } else {
      name = words[at].text
      at += 1
    }
    at = skip(source, words, at, "{")?
    let block = read_commands(source, words, at, true, false)?
    at = skip(source, words, block.next, "}")?
    var parents: List[Str] = []
    if at < words.len() and words[at].text != ";" {
      parents += [words[at].text]
      at += 1
    }
    at = skip(source, words, at, ";")?
    versions += [Version(name: name, parents: parents, global: block.global, local: block.local)]
  }
  if anonymous and versions.len() > 1 {
    return Err(fault(source, words[start].line, "anonymous version tag cannot be combined with other version tags"))
  }
  Ok(Parsed(versions: versions, next: at))
}

## Parses a version script. A word left over, such as a stray `}`, fails as trailing garbage.
export pure parse(source: Str, text: Str) -> Result[List[Version], failure.LinkError] {
  let words = tokenize(source, text)?
  let parsed = parse_versions(source, words, 0)?
  if parsed.next < words.len() { return Err(fault(source, words[parsed.next].line, "trailing garbage token")) }
  Ok(parsed.versions)
}

# The entries up to the `}` that closes the block, which is left unread.
pure read_entries(source: Str, words: List[Word], start: Int, cpp: Bool) -> Result[Entries, failure.LinkError] {
  var at = start
  var entries: List[Pattern] = []
  while at < words.len() and words[at].text != "}" {
    if words[at].text == "extern" {
      at += 1
      let inner_cpp = !word_is(words, at, "\"C\"")
      at = skip(source, words, at, if inner_cpp { "\"C++\"" } else { "\"C\"" })?
      at = skip(source, words, at, "{")?
      let inner = read_entries(source, words, at, inner_cpp)?
      entries += inner.entries
      at = skip(source, words, inner.next, "}")?
      at = skip(source, words, at, ";")?
      continue
    }
    entries += [Pattern(text: pattern_text(words[at].text, cpp), cpp: cpp, seq: at)]
    at = skip(source, words, at + 1, ";")?
  }
  Ok(Entries(entries: entries, next: at))
}

## Parses a dynamic list, `{ foo; bar*; extern "C++" { ... }; };`.
export pure parse_dynamic_list(source: Str, text: Str) -> Result[List[Pattern], failure.LinkError] {
  let words = tokenize(source, text)?
  var at = skip(source, words, 0, "{")?
  let block = read_entries(source, words, at, false)?
  at = skip(source, words, block.next, "}")?
  at = skip(source, words, at, ";")?
  if at < words.len() { return Err(fault(source, words[at].line, "trailing garbage token")) }
  Ok(block.entries)
}
