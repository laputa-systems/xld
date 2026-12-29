##! Undefined symbols: the policy `--unresolved-symbols`, `--warn-unresolved-symbols` and `--noinhibit-exec` choose,
##! the `--require-defined` names that must resolve, and the diagnostics the donor collects in one report.
##! Donor: mold elf/passes.rs `claim_unresolved_symbols`, `report_undef_errors` and input_sections.rs
##! `record_undefined_reference`.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.reloc.tls as tls
use src.version.pattern
use src.version.names as symnames
use src.demangle.demangle as spelled

const MAX_ERRORS = 3
const AMD64_TLSGD = 19
const AMD64_TLSLD = 20
const STT_FUNC = 2
const STT_FILE = 4
const STV_INTERNAL = 1
const STV_HIDDEN = 2

## How a missing definition is treated: an error, a warning, or ignored.
export enum Missing { MissingError, MissingWarn, MissingIgnore }

## The kind of `--unresolved-symbols`: reporting defaults to on except for shared outputs.
export pure policy(wanted: request.Request) -> Missing {
  let report = wanted.report_undefined ?? (wanted.output_kind != request.Shared)
  if !report { return MissingIgnore }
  if wanted.error_unresolved { MissingError } else { MissingWarn }
}

## Compiles `--undefined-glob` patterns, refusing an invalid one with the donor's message.
export pure globs(patterns: List[Str]) -> Result[List[pattern.Glob], failure.LinkError] {
  var compiled: List[pattern.Glob] = []
  for text in patterns {
    match pattern.compile(text) {
      Ok(glob) => compiled += [glob]
      Err(_) => { return Err(failure.LinkError.Usage(message: f"--undefined-glob: invalid pattern: {text}")) }
    }
  }
  Ok(compiled)
}

## True when a name matches one of the compiled patterns.
export pure matches(compiled: List[pattern.Glob], name: Str) -> Bool {
  for glob in compiled {
    if pattern.matches(glob, name) { return true }
  }
  false
}

## Error and warning messages a link reports, each message possibly several lines.
export type Finding = {errors: List[Str], warnings: List[Str]}

## Every `--require-defined` name that no definition reaches. `--noinhibit-exec` makes them warnings.
export pure require_defined(sites: Map[plan.Site], wanted: request.Request) -> Finding {
  var errors: List[Str] = []
  var warnings: List[Str] = []
  for name in wanted.require_defined {
    if name in sites { continue }
    let message = f"--require-defined: undefined symbol: {spelled.shown(name, wanted.demangle, false)}"
    if wanted.noinhibit_exec { warnings += [message] } else { errors += [message] }
  }
  Finding(errors: errors, warnings: warnings)
}

# The source file the compiler recorded as an STT_FILE local symbol, if any.
pure source_name(unit: object.Object) -> Str? {
  let table = unit.symbols
  let count = object.symbol_count(table)
  let limit = if unit.first_global < count { unit.first_global } else { count }
  for index in range(limit) {
    if object.symbol_kind(table, index) == STT_FILE { return table.names[index] }
  }
  null
}

# The function symbol of the object whose range covers offset of section, as the donor finds it for `:({func})`.
pure function_at(unit: object.Object, section: Int, offset: Int) -> Str? {
  let table = unit.symbols
  for index in range(object.symbol_count(table)) {
    if object.symbol_kind(table, index) != STT_FUNC { continue }
    let at = object.symbol_in_section(table, index)
    if at != null and (at ?? 0) == section {
      let value = table.values[index]
      if value <= offset and offset < value + table.sizes[index] { return table.names[index] }
    }
  }
  null
}

# The two lines one undefined reference contributes, joined by a newline.
pure reference_block(unit: object.Object, section_index: Int, section: object.Section, offset: Int) -> Str {
  let source = source_name(unit)
  let first = if source != null { f">>> referenced by {source ?? ""}" } else { f">>> referenced by {unit.name}:({section.name})" }
  let func = function_at(unit, section_index, offset)
  let second = if func != null { f">>>               {unit.name}:({func ?? ""})" } else { f">>>               {unit.name}" }
  f"{first}\n{second}"
}

# Whether a message is an error under `kind`, the symbol's hidden visibility, and the request's warning options. Null
# means the message is dropped.
pure classed(kind: Missing, hidden: Bool, wanted: request.Request) -> Bool? {
  if kind is MissingError or hidden {
    if !wanted.noinhibit_exec { return true }
    return if wanted.no_warnings { null } else if wanted.fatal_warnings { true } else { false }
  }
  if wanted.no_warnings { return null }
  if wanted.fatal_warnings { return true }
  false
}

## One shared library symbol as `--no-allow-shlib-undefined` inspects it.
export type ShlibSymbol = {name: Str, version: Str, default_version: Bool, undefined: Bool, bind: Int, visibility: Int}

## One shared library file for `--no-allow-shlib-undefined`: its diagnostic path, the name its DT_NEEDED entries use,
## the names it needs, and its dynamic symbols.
export type ShlibFile = {name: Str, soname: Str, needed: List[Str], symbols: List[ShlibSymbol]}

# Whether a loaded shared library defines the symbol a shared library's undefined reference names. A default-versioned
# definition satisfies an unversioned reference; a versioned reference needs that version.
pure shlib_defines(libraries: List[ShlibFile], name: Str, version: Str) -> Bool {
  for candidate in libraries {
    for other in candidate.symbols {
      if other.undefined { continue }
      if other.visibility == STV_INTERNAL or other.visibility == STV_HIDDEN { continue }
      if other.bind != abi.STB_GLOBAL and other.bind != abi.STB_WEAK { continue }
      if other.name != name { continue }
      if version == "" {
        if other.version == "" or other.default_version { return true }
      } else if other.version == version {
        return true
      }
    }
  }
  false
}

## Errors for references a shared library leaves undefined under `--no-allow-shlib-undefined`. Nothing is reported when
## a library needs one that is not loaded: that missing library might define the symbol. A hidden object definition
## cannot satisfy a shared library's reference. Donor: mold elf/passes.rs `check_shlib_undefined`.
export pure shlib_undefined(objects: List[object.Object], sites: Map[plan.Site], libraries: List[ShlibFile], wanted: request.Request) -> List[Str] {
  let allowed = wanted.allow_shlib_undefined ?? (wanted.output_kind is request.Shared)
  if allowed { return [] }
  var present: Map[Bool] = {}
  for library in libraries { present[library.soname] = true }
  for library in libraries {
    for needed in library.needed {
      if needed not in present { return [] }
    }
  }
  var hidden: Map[Bool] = {}
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let visibility = object.symbol_visibility(table, index)
      if visibility == STV_HIDDEN or visibility == STV_INTERNAL {
        hidden[symnames.symbol_key_at(table, index)] = true
      }
    }
  }
  var lines: List[Str] = []
  for library in libraries {
    for symbol in library.symbols {
      if !symbol.undefined or symbol.bind == abi.STB_WEAK { continue }
      let key = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
      var defined = false
      if let Ok(site) = sites.get(key) {
        let owner_visibility = object.symbol_visibility(objects[site.object].symbols, site.symbol)
        let owner_hidden = owner_visibility == STV_HIDDEN or owner_visibility == STV_INTERNAL
        if !owner_hidden and key not in hidden { defined = true }
      }
      if defined or shlib_defines(libraries, symbol.name, symbol.version) { continue }
      let shown = spelled.shown(symbol.name, wanted.demangle, false)
      lines += [f"{library.name}: --no-allow-shlib-undefined: undefined symbol: {shown}"]
    }
  }
  lines
}

## Errors for references to symbols whose COMDAT section a prevailing group replaced. With `--noinhibit-exec` each is
## fatal, as the donor cannot continue without a definition to refer to.
export pure discarded_comdat(objects: List[object.Object], sites: Map[plan.Site], foreign: Map[Bool], wanted: request.Request) -> List[Str] {
  var messages: List[Str] = []
  for unit in objects {
    let table = unit.symbols
    let symbol_count = object.symbol_count(table)
    for section_index, entries in unit.relocations {
      let count = object.relocation_count(entries)
      if count == 0 { continue }
      let section = unit.sections[section_index]
      if section.flags.word_and(abi.SHF_ALLOC) == 0 and section.name.starts_with(".debug_") { continue }
      let entry_symbols = entries.symbols
      for entry_index in range(count) {
        let index = entry_symbols[entry_index]
        if index == 0 or index < unit.first_global or index >= symbol_count { continue }
        let owner = object.symbol_discarded_from(table, index)
        if owner == null { continue }
        let key = symnames.symbol_key_at(table, index)
        if let Ok(site) = sites.get(key) {
          if resolves(site, objects) { continue }
        }
        let visibility = object.symbol_visibility(table, index)
        let is_hidden = visibility == STV_HIDDEN or visibility == STV_INTERNAL
        if key in foreign and !is_hidden { continue }
        let shown = spelled.shown(table.names[index], wanted.demangle, unit.is_rust)
        var message = f"{unit.name}: {shown} refers to a discarded COMDAT section probably due to an ODR violation"
        let claiming = owner ?? 0
        if claiming >= 0 and claiming < objects.len() {
          message += f"\n>>> prevailing definition is in {objects[claiming].name}"
        }
        if wanted.noinhibit_exec { message = "fatal: " + message }
        messages += [message]
      }
    }
  }
  messages
}

# A symbol the linker defined in .plt only stands in for a relocation target; it is not a definition for diagnostics.
pure resolves(site: plan.Site, objects: List[object.Object]) -> Bool {
  let unit = objects[site.object]
  if unit.name != "<linker>" { return true }
  let section = object.symbol_in_section(unit.symbols, site.symbol)
  if section != null { return !(section < unit.sections.len() and unit.sections[section ?? 0].name == ".plt") }
  true
}

## Every unresolved reference the request reports, grouped by symbol in first-reference order. References come from the
## relocations of every object in input order; a weak reference, a definition reached from anywhere, a null symbol and
## a reference in a discarded section are not unresolved. `foreign` names the symbols the shared libraries define; a
## hidden reference cannot bind to one. Up to three references of a symbol are shown, then the count of the rest. Under
## `--unresolved-symbols=ignore-all` a non-hidden symbol is skipped; `--warn-unresolved-symbols` warns;
## `--noinhibit-exec` turns errors into warnings. Hidden visibility is an error even when unresolved symbols are ignored.
export pure references(resolution: plan.Resolution, wanted: request.Request, kind: Missing, foreign: Map[Bool] = {}) -> Finding {
  var order: List[Str] = []
  var messages: Map[List[Str]] = {}
  var hidden: Map[Bool] = {}
  var rust: Map[Bool] = {}
  for object_index, unit in resolution.objects {
    let table = unit.symbols
    let symbol_count = object.symbol_count(table)
    for section_index, entries in unit.relocations {
      let count = object.relocation_count(entries)
      if count == 0 { continue }
      let section = unit.sections[section_index]
      let entry_symbols = entries.symbols
      let entry_offsets = entries.offsets
      let entry_kinds = entries.kinds
      # Only a rewritten general-dynamic or local-dynamic sequence absorbs the call after it (an Amd64 TLSGD or TLSLD
      # pair), so a reference that call makes (to __tls_get_addr) is not one this link has to satisfy; the pair is
      # read in offset order, as the donor scans. Sections without such a kind keep input order.
      var amd64_tls_pair = false
      if unit.machine is request.Amd64 {
        for kind in entry_kinds {
          if kind == AMD64_TLSGD or kind == AMD64_TLSLD { amd64_tls_pair = true }
        }
      }
      var sorted: List[Int]? = null
      if amd64_tls_pair {
        var order_positions = [entry_index for entry_index in range(count)]
        if count > 1 { order_positions = order_positions |> sort-by { |entry_index| entry_offsets[entry_index] } }
        sorted = order_positions
      }
      var position = 0
      while position < count {
        let entry_index = if sorted != null { (sorted ?? [])[position] } else { position }
        if amd64_tls_pair {
          let entry_kind = entry_kinds[entry_index]
          let dynamic_pair = entry_kind == AMD64_TLSGD or entry_kind == AMD64_TLSLD
          if dynamic_pair and tls.rewritten(unit.machine, wanted.output_kind, wanted.relax, section.data, entry_kind, entry_offsets[entry_index]) {
            position += 2
            continue
          }
        }
        position += 1
        let index = entry_symbols[entry_index]
        if index == 0 or index < unit.first_global or index >= symbol_count { continue }
        let tag = object.symbol_place_tag(table, index)
        if tag != object.PLACE_UNDEFINED { continue }
        let discarded = object.symbol_discarded_from(table, index)
        if discarded != null { continue }
        let bind = object.symbol_bind(table, index)
        if bind == abi.STB_WEAK { continue }
        let key = symnames.symbol_key_at(table, index)
        let visibility = object.symbol_visibility(table, index)
        let is_hidden = visibility == STV_HIDDEN or visibility == STV_INTERNAL
        let known = resolution.sites.get(key)
        if let Ok(site) = known {
          if resolves(site, resolution.objects) { continue }
        }
        if key in foreign and !is_hidden { continue }
        if kind is MissingIgnore and !is_hidden { continue }
        if key not in messages {
          order += [key]
          messages[key] = []
          hidden[key] = is_hidden
          rust[key] = unit.is_rust
        } else if is_hidden {
          hidden[key] = true
        }
        messages[key] = (messages.get(key) ?? []) + [reference_block(unit, section_index, section, entry_offsets[entry_index])]
      }
    }
  }
  var errors: List[Str] = discarded_comdat(resolution.objects, resolution.sites, foreign, wanted)
  var warnings: List[Str] = []
  for key in order {
    let name = spelled.shown(symnames.base(key), wanted.demangle, rust.get(key) ?? false)
    let refs = messages.get(key) ?? []
    var lines: List[Str] = [f"undefined symbol: {name}"]
    let shown = if refs.len() > MAX_ERRORS { MAX_ERRORS } else { refs.len() }
    for index in range(shown) { lines += [refs[index]] }
    if refs.len() > MAX_ERRORS { lines += [f">>> referenced {refs.len() - MAX_ERRORS} more times"] }
    let message = lines.join("\n")
    let severity = classed(kind, hidden.get(key) ?? false, wanted)
    if severity == null { continue }
    if severity ?? false { errors += [message] } else { warnings += [message] }
  }
  Finding(errors: errors, warnings: warnings)
}
