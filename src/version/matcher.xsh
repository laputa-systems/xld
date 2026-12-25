##! Which version a symbol name gets, and whether a name is in a dynamic list, as the donor's
##! elf/passes.rs apply_version_script and mark_dynamic_symbols decide it.
##!
##! Rules for a version script, each as the donor applies it:
##! - An exact name beats every wildcard, in a local or a global list. For a repeated exact name the first one wins.
##! - Among wildcards, a pattern of a later version beats one of an earlier version, and a global pattern beats any
##!   `local:` pattern, however late. Patterns of one version tie, and they name one version.
##! - A bare `*` is no pattern: the last one in the file sets the version of names nothing else matches.
##! - Patterns inside `extern "C++"` match the demangled name, wildcard or not.

use src.contracts.failure
use src.version.pattern
use src.version.versions

## What a version script does with a name: hides it, or gives it the version at that index of the parsed list.
export enum Binding { Hidden, Versioned(Int) }

type Rule = {glob: pattern.Glob, rank: Int, binding: Binding}

## An exact name of a version script, in file order.
export type Exact = {name: Str, binding: Binding}

## A compiled version script.
export type Matcher = {exact: Map[Binding], exacts: List[Exact], plain: List[Rule], demangled: List[Rule], fallback: Binding?}

## A compiled dynamic list.
export type Listed = {exact: Map[Bool], names: List[Str], plain: List[pattern.Glob], demangled: List[pattern.Glob]}

# One pattern with the version that owns it, and whether it came from `local:`.
type Entry = {pattern: versions.Pattern, local: Bool, version: Int}

pure in_file_order(version: versions.Version, index: Int) -> List[Entry] {
  let globals = [Entry(pattern: entry, local: false, version: index) for entry in version.global]
  let locals = [Entry(pattern: entry, local: true, version: index) for entry in version.local]
  (globals + locals) |> sort-by .pattern.seq
}

pure binding_of(entry: Entry) -> Binding {
  if entry.local { Hidden } else { Versioned(entry.version) }
}

## Compiles the versions of one script. A pattern the matcher cannot read fails with `invalid version pattern`.
export pure build(list: List[versions.Version]) -> Result[Matcher, failure.LinkError] {
  var exact: Map[Binding] = {}
  var exacts: List[Exact] = []
  var plain: List[Rule] = []
  var demangled: List[Rule] = []
  var fallback: Binding? = null
  for index, version in list {
    for entry in in_file_order(version, index) {
      let binding = binding_of(entry)
      let text = entry.pattern.text
      let rank = if entry.local { 0 } else { index + 1 }
      if text == "*" {
        fallback = binding
      } else if entry.pattern.cpp {
        demangled += [Rule(glob: pattern.compile(text)?, rank: rank, binding: binding)]
      } else if pattern.has_wildcard(text) {
        plain += [Rule(glob: pattern.compile(text)?, rank: rank, binding: binding)]
      } else {
        exacts += [Exact(name: text, binding: binding)]
        if text not in exact { exact[text] = binding }
      }
    }
  }
  Ok(Matcher(exact: exact, exacts: exacts, plain: plain, demangled: demangled, fallback: fallback))
}

type Best = {rank: Int, found: Binding?}

pure best(rules: List[Rule], name: Str, rank: Int, found: Binding?) -> Best {
  var top = rank
  var winner = found
  for rule in rules {
    if rule.rank > top and pattern.matches(rule.glob, name) {
      top = rule.rank
      winner = rule.binding
    }
  }
  Best(rank: top, found: winner)
}

## The binding of a symbol name, or null when the script says nothing about it. demangled is the C++ demangling
## of the name, or null when the name is not a mangled one; patterns of `extern "C++"` then read the name itself.
export pure lookup(matcher: Matcher, name: Str, demangled: Str?) -> Binding? {
  if name in matcher.exact { return matcher.exact[name] }
  lookup_wild(matcher, name, demangled)
}

## Like lookup, but exact names do not count. The donor looks exact names up by the interned name, which a
## `foo@VERSION` definition does not have; it still matches wildcards and `*` by `foo`.
export pure lookup_wild(matcher: Matcher, name: Str, demangled: Str?) -> Binding? {
  let first = best(matcher.plain, name, -1, null)
  let second = best(matcher.demangled, demangled ?? name, first.rank, first.found)
  if second.found != null { second.found } else { matcher.fallback }
}

## Compiles the entries of a dynamic list.
export pure build_list(entries: List[versions.Pattern]) -> Result[Listed, failure.LinkError] {
  var exact: Map[Bool] = {}
  var names: List[Str] = []
  var plain: List[pattern.Glob] = []
  var demangled: List[pattern.Glob] = []
  for entry in entries {
    if entry.cpp {
      demangled += [pattern.compile(entry.text)?]
    } else if pattern.has_wildcard(entry.text) {
      plain += [pattern.compile(entry.text)?]
    } else {
      names += [entry.text]
      exact[entry.text] = true
    }
  }
  Ok(Listed(exact: exact, names: names, plain: plain, demangled: demangled))
}

## True when a dynamic list names the symbol, by exact name, by wildcard, or by `extern "C++"` pattern on demangled.
export pure listed(list: Listed, name: Str, demangled: Str?) -> Bool {
  if name in list.exact { return true }
  listed_wild(list, name, demangled)
}

## Like listed, but exact names do not count (see lookup_wild).
export pure listed_wild(list: Listed, name: Str, demangled: Str?) -> Bool {
  for glob in list.plain {
    if pattern.matches(glob, name) { return true }
  }
  for glob in list.demangled {
    if pattern.matches(glob, demangled ?? name) { return true }
  }
  false
}
