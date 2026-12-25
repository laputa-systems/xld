##! Which version, and whether it is exported, for every defined global symbol of the objects, as the donor's
##! elf/passes.rs decides it with apply_version_script, parse_symbol_version, mark_dynamic_symbols and
##! should_export, and elf/linker_script.rs with read_version_script.
##!
##! Order of decision, first to last:
##! 1. Version scripts. Every version name of every script, in the order given, gets the next definition index,
##!    counting from 2 after the names in Options.versions; the anonymous node `{ ... };` is index 1, global and
##!    unversioned. A name is looked up in this order: an exact name (the first one in the files wins, `local:` or
##!    `global:`), then the wildcard patterns and the `extern "C++"` patterns on the demangled name (a global
##!    pattern beats any `local:` pattern; among global patterns the later version beats the earlier one; patterns
##!    of one version tie), then the last bare `*`. A name nothing matches stays unspecified.
##! 2. Export. Unspecified is exported with `-shared`, with `--export-dynamic`, or for data with
##!    `--dynamic-list-data`; local is never exported; any version is. A hidden symbol is never exported. In an
##!    executable, a symbol a shared library refers to is exported unless a script made it local. Then dynamic
##!    lists export what they match, also local ones, but never a hidden symbol. In a shared object a dynamic list
##!    exports nothing more.
##! 3. `foo@VERSION` and `foo@@VERSION` in the name. With `-shared` this comes before step 2 and applies to every
##!    such symbol; in an executable it comes after step 2, applies only to exported symbols, and does nothing when
##!    no version is defined at all. `foo@@` is global and unversioned. `foo@@V` is the default version and
##!    `foo@V` is hidden. A version that is not defined fails in a shared object and means global in an
##!    executable. A plain `foo` of the same object with the script's `*` version or the same version as the
##!    suffix is made local and not exported.
##!
##! Names with a suffix are known by their whole text, except `foo@@V`, which is `foo`. Scripts and dynamic lists
##! match the name before the `@`, but an exact name of a script or a list matches only a name without suffix.
##! The caller gives only the definitions that won resolution, and does the demangling: demangled is the C++
##! demangling of the name before the `@`, or null when it is not a mangled name.

use src.contracts.failure
use src.version.matcher
use src.version.pattern
use src.version.versions

## A version script and the name its messages use.
export type Script = {source: Str, versions: List[versions.Version]}

## A dynamic list, `--export-dynamic-symbol` patterns included, and the name its messages use.
export type Listing = {source: Str, patterns: List[versions.Pattern]}

## A defined global symbol of an object. name is the symbol's name as written, with a `@` suffix if it has one.
## place is the same for two symbols of one object that name one place, which `.symver` makes.
export type Symbol = {
  name: Str,
  demangled: Str? = null,
  file: Str,
  object: Int,
  place: Int = 0,
  hidden: Bool = false,
  is_func: Bool = false,
  exclude_libs: Bool = false,
  referenced_by_shared: Bool = false,
}

## shared is `-shared`. versions are definitions made before the scripts, as `--default-symver` makes one.
## foreign are the names defined by shared libraries; a script's exact name that is one of them is not unmatched.
export type Options = {
  shared: Bool = false,
  export_dynamic: Bool = false,
  dynamic_list_data: Bool = false,
  versions: List[Str] = [],
  foreign: List[Str] = [],
}

## The version of a symbol. Versioned holds the definition index, 2 or more, and whether the symbol is hidden:
## a `foo@V` symbol is, and a script's never is.
export enum Slot { Local, Global, Versioned(Int, Bool) }

## What happens to one symbol, at the same index as the input.
export type Placed = {slot: Slot, exported: Bool}

## A version definition, in the order of the index, which starts at 2.
export type Definition = {name: Str, parents: List[Str], index: Int}

## An exact name of a script that no object or shared library defines. It matters for `--no-undefined-version`.
export type Unmatched = {source: Str, version: Str, name: Str}

## Two definitions of one place, a plain `foo` and a `foo@V`: indices into the symbols.
export type Alias = {plain: Int, versioned: Int}

## The result. symbols is in the order of the input.
export type Assignment = {symbols: List[Placed], definitions: List[Definition], unmatched: List[Unmatched], aliases: List[Alias]}

const LOCAL = 0
const GLOBAL = 1
const UNSPECIFIED = 65535
const HIDDEN = 32768
const INDEX_MASK = 32767
const FIRST_INDEX = 2

type Named = {key: Str, base: Str, symver: Bool, default: Bool, version: Str}

pure at_sign(name: Str) -> Int {
  for index in range(name.byte_len()) {
    if (name.byte_at(index) ?? 0) == 64 { return index }
  }
  -1
}

# The donor reads `foo@V` as symbol `foo@V` of name `foo`, `foo@@V` as symbol `foo`, and a final `foo@` as itself.
pure parse_name(name: Str) -> Named {
  let at = at_sign(name)
  if at < 0 { return Named(key: name, base: name, symver: false, default: false, version: "") }
  let base = name.byte_slice(0, at)
  let rest = name.byte_slice(at)
  if rest == "@" { return Named(key: name, base: name, symver: false, default: false, version: "") }
  if rest.starts_with("@@") {
    return Named(key: base, base: base, symver: true, default: true, version: rest.byte_slice(2))
  }
  Named(key: name, base: base, symver: true, default: false, version: rest.byte_slice(1))
}

pure code_of(found: matcher.Binding?, index_of: List[Int]) -> Int {
  if found == null { return UNSPECIFIED }
  match found {
    matcher.Hidden => LOCAL
    matcher.Versioned(index) => index_of[index]
  }
}

pure slot_of(code: Int) -> Slot {
  if code == LOCAL {
    Local
  } else if code == GLOBAL or code == UNSPECIFIED {
    Global
  } else {
    Versioned(code.word_and(INDEX_MASK), code.word_and(HIDDEN) != 0)
  }
}

pure should_export(symbol: Symbol, code: Int, options: Options) -> Bool {
  if symbol.hidden { return false }
  if code == UNSPECIFIED {
    if options.dynamic_list_data and !symbol.is_func { return true }
    if options.shared { return !symbol.exclude_libs }
    return options.export_dynamic
  }
  code != LOCAL
}

pure bad_list_entry(listing: Listing) -> Result[Unit, failure.LinkError] {
  for entry in listing.patterns {
    if entry.cpp or pattern.has_wildcard(entry.text) {
      match pattern.compile(entry.text) {
        Ok(_) => ()
        Err(_) => return Err(failure.LinkError.Usage(message: f"{listing.source}: invalid dynamic list entry: {entry.text}"))
      }
    }
  }
  Ok(())
}

pure unmatched_names(scripts: List[Script], defined: Map[Int], foreign: List[Str]) -> List[Unmatched] {
  var seen: Map[Bool] = {}
  var known: Map[Bool] = {}
  for name in foreign { known[name] = true }
  var found: List[Unmatched] = []
  for script in scripts {
    for version in script.versions {
      let entries = (version.global + version.local) |> sort-by .seq
      for entry in entries {
        if entry.cpp or entry.text == "*" or pattern.has_wildcard(entry.text) or entry.text in seen { continue }
        seen[entry.text] = true
        if entry.text not in defined and entry.text not in known {
          let label = if version.name.is_empty() { "global" } else { version.name }
          found += [Unmatched(source: script.source, version: label, name: entry.text)]
        }
      }
    }
  }
  found
}

type State = {codes: List[Int], exported: List[Bool], aliases: List[Alias]}

# Step 3: the `@` suffixes, in input order, as one suffix may read what another has just set.
pure suffix_pass(symbols: List[Symbol], names: List[Named], by_key: Map[Int], defined: Map[Int], default_code: Int, options: Options, start: State) -> Result[State, failure.LinkError] {
  if !options.shared and defined.is_empty() { return Ok(start) }
  var state = start
  for index, symbol in symbols {
    let named = names[index]
    if !named.symver or (!options.shared and !state.exported[index]) { continue }
    if named.version.is_empty() {
      state.codes[index] = GLOBAL
      continue
    }
    if named.version not in defined {
      if !options.shared {
        state.codes[index] = GLOBAL
        continue
      }
      let message = f"{symbol.file}: symbol {named.base} has undefined version {named.version}"
      return Err(failure.LinkError.Malformed(input: symbol.file, message: message))
    }
    let wanted = defined[named.version]
    let code = if named.default { wanted } else { wanted.word_or(HIDDEN) }
    state.codes[index] = code
    if named.base not in by_key { continue }
    let plain = by_key[named.base]
    if plain == index or symbols[plain].object != symbol.object or names[plain].symver { continue }
    let before = state.codes[plain]
    if before == default_code or before.word_and(INDEX_MASK) == code.word_and(INDEX_MASK) {
      state.codes[plain] = LOCAL
      state.exported[plain] = false
    }
    if symbols[plain].place == symbol.place {
      state.aliases += [Alias(plain: plain, versioned: index)]
    }
  }
  Ok(state)
}

## Decides the version and the export of every symbol. Fails for a pattern the matcher cannot read, and, in a
## shared object, for the first `foo@V` whose V no script or option defines, as the donor words it.
export pure assign(scripts: List[Script], lists: List[Listing], symbols: List[Symbol], options: Options) -> Result[Assignment, failure.LinkError] {
  var all: List[versions.Version] = []
  var index_of: List[Int] = []
  var definitions: List[Definition] = []
  var defined_versions: Map[Int] = {}
  var next = FIRST_INDEX
  for name in options.versions {
    definitions += [Definition(name: name, parents: [], index: next)]
    defined_versions[name] = next
    next += 1
  }
  for script in scripts {
    for version in script.versions {
      all += [version]
      if version.name.is_empty() {
        index_of += [GLOBAL]
      } else {
        index_of += [next]
        definitions += [Definition(name: version.name, parents: version.parents, index: next)]
        defined_versions[version.name] = next
        next += 1
      }
    }
  }
  let compiled = matcher.build(all)?
  var patterns: List[versions.Pattern] = []
  for listing in lists {
    bad_list_entry(listing)?
    patterns += listing.patterns
  }
  let listed = matcher.build_list(patterns)?
  let default_code = code_of(compiled.fallback, index_of)

  let count = symbols.len()
  var names: List[Named] = []
  var by_key: Map[Int] = {}
  var codes: List[Int] = []
  var exported: List[Bool] = []
  for index, symbol in symbols {
    let named = parse_name(symbol.name)
    names += [named]
    if named.key not in by_key { by_key[named.key] = index }
    let found = if named.key == named.base {
      matcher.lookup(compiled, named.base, symbol.demangled)
    } else {
      matcher.lookup_wild(compiled, named.base, symbol.demangled)
    }
    codes += [code_of(found, index_of)]
    exported += [false]
  }

  var state = State(codes: codes, exported: exported, aliases: [])
  if options.shared {
    state = suffix_pass(symbols, names, by_key, defined_versions, default_code, options, state)?
  }
  for index in range(count) {
    let symbol = symbols[index]
    var now = state.exported[index] or should_export(symbol, state.codes[index], options)
    if !options.shared and symbol.referenced_by_shared and !symbol.hidden and state.codes[index] != LOCAL { now = true }
    if !options.shared and !symbol.hidden {
      let named = names[index]
      let hit = if named.key == named.base {
        matcher.listed(listed, named.base, symbol.demangled)
      } else {
        matcher.listed_wild(listed, named.base, symbol.demangled)
      }
      if hit { now = true }
    }
    state.exported[index] = now
  }
  if !options.shared {
    state = suffix_pass(symbols, names, by_key, defined_versions, default_code, options, state)?
  }

  var placed: List[Placed] = []
  for index in range(count) {
    placed += [Placed(slot: slot_of(state.codes[index]), exported: state.exported[index])]
  }
  let unmatched = unmatched_names(scripts, by_key, options.foreign)
  Ok(Assignment(symbols: placed, definitions: definitions, unmatched: unmatched, aliases: state.aliases))
}
