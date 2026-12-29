##! Applies version scripts and dynamic lists to a link. The definitions of input objects that won resolution become
##! the symbols src.version.assign decides; what it decides is what src.linker.dynamicout writes to the dynamic tables
##! and what src.emit.symbols writes local in the symbol table.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.demangle.demangle
use src.dynamic.versions as vtable
use src.io.inputs as inputs
use src.version.assign
use src.version.matcher
use src.version.names as symnames
use src.version.versions

## The parsed version scripts and dynamic lists of a request.
export type Sources = {scripts: List[assign.Script], lists: List[assign.Listing]}

## What the scripts decide: the version definitions in index order from two, the export and version of every defined
## object symbol, the symbols written local in the symbol table, the names a dynamic list matches, and the warnings.
export type Applied = {
  definitions: List[Str],
  exported: Map[Bool],
  version: Map[Str],
  hidden: Map[Bool],
  localized: Map[Bool],
  listed: Map[Bool],
  warnings: List[Str],
}

## Where an imported reference binds: the shared library symbol's identity, its table name, its version binding, and
## the index of the library in the inputs when a library defines it.
export type ImportBinding = {id: Str, name: Str, binding: vtable.Binding, bind: Int, kind: Int, visibility: Int, library: Int? = null, variant_pcs: Bool = false}

const STV_INTERNAL = 1
const STV_HIDDEN = 2
const STT_FUNC = 2
const STT_GNU_IFUNC = 10

pure name_base(name: Str) -> Str {
  symnames.base(name)
}

pure has_suffix(name: Str) -> Bool {
  name_base(name) != name and !name.ends_with("@")
}

pure demangled(name: Str) -> Str? {
  let base = name_base(name)
  let text = demangle.demangle_cpp(base)
  if text == base { null } else { text }
}

## The last component of a path, as the default version and the base entry of `.gnu.version_d` name it.
export pure base_name(path: Str) -> Str {
  var end = path.byte_len()
  while end > 0 and (path.byte_at(end - 1) ?? 0) == 47 { end -= 1 }
  var start = end
  while start > 0 and (path.byte_at(start - 1) ?? 0) != 47 { start -= 1 }
  path.byte_slice(start, end - start)
}

## Where a library input's name in DT_NEEDED and in version needs comes from: its DT_SONAME, or the path given on the
## command line, or the file name when -l searched for it.
export pure library_name(input: inputs.DynamicInput) -> Str {
  if input.library.soname != null {
    let named = input.library.soname ?? ""
    if named != "" { return named }
  }
  if input.searched {
    let base = base_name(input.path)
    if base != "" { return base }
  }
  input.path
}

## The names the undefined references of shared library inputs ask for, so that an archive member defining one is
## extracted.
export pure library_references(libraries: List[inputs.DynamicInput]) -> List[Str] {
  var refs: List[Str] = []
  for input in libraries {
    for symbol in input.library.symbols {
      if !symbol.undefined or symbol.bind == abi.STB_WEAK { continue }
      let key = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
      if key not in refs { refs += [key] }
    }
  }
  refs
}

pure reference_version(key: Str) -> Str {
  let suffix = symnames.suffix(key)
  if suffix == "" or suffix == "@" { return "" }
  if suffix.starts_with("@@") { suffix.byte_slice(2) } else { suffix.byte_slice(1) }
}

type ReferenceParts = {name: Str, version: Str}

pure reference_parts(reference: Str) -> ReferenceParts {
  let suffix = symnames.suffix(reference)
  if suffix == "" { return ReferenceParts(name: reference, version: "") }
  let name = reference.byte_slice(0, reference.byte_len() - suffix.byte_len())
  let version = if suffix == "@" { "" } else if suffix.starts_with("@@") { suffix.byte_slice(2) } else { suffix.byte_slice(1) }
  ReferenceParts(name: name, version: version)
}

# An import is weak only when every object reference to it is weak.
pure import_bind(reference: Str, objects: List[object.Object], fallback: Int) -> Int {
  var found = false
  var weak = true
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag != object.PLACE_UNDEFINED { continue }
      if table.names[index] != reference { continue }
      found = true
      let bind = object.symbol_bind(table, index)
      if bind != abi.STB_WEAK { weak = false }
    }
  }
  if !found { return fallback }
  if weak { abi.STB_WEAK } else { abi.STB_GLOBAL }
}

## One visible library definition, as the index lists it under its name.
export type ImportCandidate = {input: Int, symbol: Int, version: Str, default_version: Bool, bind: Int, kind: Int, version_index: Int, variant_pcs: Bool = false}

## The visible definitions of every library, in command-line order, and the undefined references of the objects. It
## lets a link with many imports resolve each one without scanning every library symbol.
export type ImportIndex = {
  libraries: List[inputs.DynamicInput],
  candidates: Map[List[ImportCandidate]],
  undefined_binds: Map[Int],
  first_references: Map[object.Symbol],
}

## Nothing decided: no exports, versions, locals or warnings.
export pure nothing() -> Applied {
  Applied(definitions: [], exported: {}, version: {}, hidden: {}, localized: {}, listed: {}, warnings: [])
}

## Builds the lookup tables resolve_import_indexed uses.
export pure import_index(libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> ImportIndex {
  var candidates: Map[List[ImportCandidate]] = {}
  for input_index, input in libraries {
    for symbol_index, symbol in input.library.symbols {
      if symbol.undefined or symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      let entry = ImportCandidate(input: input_index, symbol: symbol_index, version: symbol.version, default_version: symbol.default_version, bind: symbol.bind, kind: symbol.kind, version_index: symbol.version_index, variant_pcs: symbol.variant_pcs)
      candidates[symbol.name] = (candidates.get(symbol.name) ?? []) + [entry]
    }
  }
  var undefined_binds: Map[Int] = {}
  var first_references: Map[object.Symbol] = {}
  for unit in objects {
    let table = unit.symbols
    let names = table.names
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag != object.PLACE_UNDEFINED { continue }
      let key = names[index]
      if key not in first_references { first_references[key] = object.symbol_at(table, index) }
      let bind_code = object.symbol_bind(table, index)
      if key not in undefined_binds {
        undefined_binds[key] = if bind_code == abi.STB_WEAK { abi.STB_WEAK } else { abi.STB_GLOBAL }
      } else {
        let known = undefined_binds.get(key) ?? abi.STB_GLOBAL
        if known != abi.STB_WEAK or bind_code != abi.STB_WEAK {
          undefined_binds[key] = abi.STB_GLOBAL
        }
      }
    }
  }
  ImportIndex(libraries: libraries, candidates: candidates, undefined_binds: undefined_binds, first_references: first_references)
}

## Resolves an imported reference to its library symbol and table binding. A reference with a version suffix binds to
## that version; an unversioned reference binds to an unversioned symbol or a default-versioned one.
export pure resolve_import_indexed(index: ImportIndex, reference: Str) -> ImportBinding {
  let parts = reference_parts(reference)
  let name = parts.name
  let version = parts.version
  for entry in index.candidates.get(name) ?? [] {
    let matched = if version == "" { entry.version == "" or entry.default_version } else { entry.version == version }
    if !matched { continue }
    let input = index.libraries[entry.input]
    let bind = match index.undefined_binds.get(reference) {
      Ok(aggregate) => aggregate
      Err(_) => entry.bind
    }
    let binding = if entry.version_index > 1 {
      vtable.Needed(library_name(input), entry.version, entry.version_index)
    } else {
      vtable.Plain
    }
    return ImportBinding(id: f"i:{entry.input}:{entry.symbol}", name: name, binding: binding, bind: bind, kind: entry.kind, visibility: 0, library: entry.input, variant_pcs: entry.variant_pcs)
  }
  match index.first_references.get(reference) {
    Ok(symbol) => ImportBinding(id: f"u:{reference}", name: name, binding: vtable.Undef, bind: symbol.bind, kind: symbol.kind, visibility: symbol.visibility, variant_pcs: symbol.variant_pcs)
    Err(_) => ImportBinding(id: f"u:{reference}", name: name, binding: vtable.Undef, bind: abi.STB_GLOBAL, kind: 0, visibility: 0)
  }
}

## Resolves one imported reference after building the index for it.
export pure resolve_import(reference: Str, libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> ImportBinding {
  resolve_import_indexed(import_index(libraries, objects), reference)
}

pure default_name(wanted: request.Request) -> Str {
  if let soname = wanted.soname { soname } else { base_name(wanted.output) }
}

## The name of the base entry of `.gnu.version_d`: the soname, else the output file name.
export pure verdef_base(wanted: request.Request) -> Str {
  default_name(wanted)
}

pure foreign_names(libraries: List[inputs.DynamicInput]) -> List[Str] {
  var names: List[Str] = []
  var seen: Map[Bool] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined or symbol.name in seen { continue }
      seen[symbol.name] = true
      names += [symbol.name]
    }
  }
  names
}

pure referenced_names(libraries: List[inputs.DynamicInput]) -> Map[Bool] {
  var names: Map[Bool] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      names[symbol.name] = true
      if symbol.version != "" { names[symbol.name + "@" + symbol.version] = true }
    }
  }
  names
}

pure from_excluded_archive(unit_name: Str, patterns: List[Str]) -> Bool {
  if patterns.is_empty() { return false }
  var container = ""
  for index in range(unit_name.byte_len()) {
    if (unit_name.byte_at(index) ?? 0) == 40 { container = unit_name.byte_slice(0, index); break }
  }
  if container == "" or !unit_name.ends_with(")") { return false }
  if "ALL" in patterns { return true }
  container in patterns or base_name(container) in patterns
}

# The assign inputs of the winning definitions, in object order, and whether each is weak.
type Collected = {symbols: List[assign.Symbol], weak: List[Bool]}

pure collect(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], exclude_libs: List[Str]) -> Collected {
  let referenced = referenced_names(libraries)
  var symbols: List[assign.Symbol] = []
  var weak: List[Bool] = []
  for object_index, unit in objects {
    let table = unit.symbols
    let names = table.names
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON { continue }
      let name = names[index]
      guard let site = sites.get(name) else { continue }
      if site.object != object_index or site.symbol != index { continue }
      let visibility = object.symbol_visibility(table, index)
      let hidden = visibility == STV_INTERNAL or visibility == STV_HIDDEN
      let raw_name = symnames.raw_at(table, index)
      let kind = object.symbol_kind(table, index)
      let bind = object.symbol_bind(table, index)
      var place = 0
      if tag == object.PLACE_IN_SECTION {
        place = table.sections[index] * 4294967296 + table.values[index]
      }
      symbols += [assign.Symbol(
        name: raw_name,
        demangled: demangled(raw_name),
        file: unit.name,
        object: object_index,
        place: place,
        hidden: hidden,
        is_func: kind == STT_FUNC or kind == STT_GNU_IFUNC,
        exclude_libs: from_excluded_archive(unit.name, exclude_libs),
        referenced_by_shared: raw_name in referenced or name in referenced,
      )]
      weak += [bind == abi.STB_WEAK]
    }
  }
  Collected(symbols: symbols, weak: weak)
}

pure definition_name(definitions: List[assign.Definition], index: Int) -> Str {
  for definition in definitions {
    if definition.index == index { return definition.name }
  }
  ""
}

# Both `foo@V` and `foo@@V` exported at one version are one versioned name; exporting both would leave the loader to
# choose. Donor: mold elf/passes.rs `check_symbol_version_conflicts`.
pure refused_conflict(symbols: List[assign.Symbol], weak: List[Bool], placed: List[assign.Placed]) -> Result[Unit, failure.LinkError] {
  var defaults: Map[Str] = {}
  for index, symbol in symbols {
    if !placed[index].exported or weak[index] { continue }
    match placed[index].slot {
      assign.Versioned(which, false) => {
        let key = f"{name_base(symbol.name)}|{which}"
        if key not in defaults { defaults[key] = symbol.file }
      }
      else => ()
    }
  }
  for index, symbol in symbols {
    if !placed[index].exported or weak[index] { continue }
    match placed[index].slot {
      assign.Versioned(which, true) => {
        let key = f"{name_base(symbol.name)}|{which}"
        match defaults.get(key) {
          Ok(other) => return Err(failure.LinkError.Report(lines: [f"duplicate symbol: {symbol.file}: {other}: {symbol.name}"]))
          Err(_) => ()
        }
      }
      else => ()
    }
  }
  Ok(())
}

# The exported map when no script, dynamic list or default version applies and every name is plain. Null when a
# versioned name or an option needs the full assignment.
pure plain_exports(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], wanted: request.Request, shared: Bool) -> Applied? {
  var referenced: Map[Bool] = {}
  if !shared { referenced = referenced_names(libraries) }
  let static_output = wanted.output_kind is request.Static or wanted.output_kind is request.StaticPie
  if static_output and !wanted.export_dynamic and !wanted.dynamic_list_data and referenced.is_empty() {
    return nothing()
  }
  var exported: Map[Bool] = {}
  for object_index, unit in objects {
    let table = unit.symbols
    let names = table.names
    for index in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON { continue }
      let raw_name = names[index]
      guard let site = sites.get(raw_name) else { continue }
      if site.object != object_index or site.symbol != index { continue }
      let suffix = object.symbol_suffix(table, index)
      if suffix != "" { return null }
      if raw_name.find("@") != null { return null }
      let visibility = object.symbol_visibility(table, index)
      let hidden = visibility == STV_INTERNAL or visibility == STV_HIDDEN
      let kind = object.symbol_kind(table, index)
      var take = false
      if !hidden {
        if shared {
          take = true
        } else {
          var listed_data = false
          if wanted.dynamic_list_data {
            if kind != STT_FUNC {
              if kind != STT_GNU_IFUNC { listed_data = true }
            }
          }
          if wanted.export_dynamic {
            take = true
          } else if listed_data {
            take = true
          } else if raw_name in referenced {
            take = true
          }
        }
      }
      exported[raw_name] = take
    }
  }
  Applied(definitions: [], exported: exported, version: {}, hidden: {}, localized: {}, listed: {}, warnings: [])
}

## Decides versions and exports for the definitions of objects that won resolution. Anything the scripts decide is
## checked here: an invalid pattern or a `.symver` name whose version is undefined fails the link.
export pure apply(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], wanted: request.Request, sources: Sources) -> Result[Applied, failure.LinkError] {
  if sources.scripts.is_empty() and sources.lists.is_empty() and !wanted.default_symver and wanted.exclude_libs.is_empty() and wanted.output_kind != request.Relocatable {
    let plain = plain_exports(objects, sites, libraries, wanted, wanted.output_kind is request.Shared)
    if plain != null { return Ok(plain ?? nothing()) }
  }
  let collected = collect(objects, sites, libraries, wanted.exclude_libs)
  let symbols = collected.symbols
  let shared = wanted.output_kind is request.Shared
  let created = if wanted.default_symver { [default_name(wanted)] } else { [] }
  let options = assign.Options(
    shared: shared,
    export_dynamic: wanted.export_dynamic,
    dynamic_list_data: wanted.dynamic_list_data,
    versions: created,
    foreign: foreign_names(libraries),
  )
  let done = assign.assign(sources.scripts, sources.lists, symbols, options)?
  let dynamic = wanted.output_kind is request.Pie or wanted.output_kind is request.Shared
  if dynamic and !wanted.allow_multiple_definition { refused_conflict(symbols, collected.weak, done.symbols)? }
  var patterns: List[versions.Pattern] = []
  for listing in sources.lists { patterns += listing.patterns }
  let compiled = matcher.build_list(patterns)?
  var exported: Map[Bool] = {}
  var version: Map[Str] = {}
  var hidden: Map[Bool] = {}
  var localized: Map[Bool] = {}
  var listed: Map[Bool] = {}
  for index, symbol in symbols {
    let placed = done.symbols[index]
    let key = symnames.key(symbol.name)
    exported[key] = placed.exported
    match placed.slot {
      assign.Local => localized[key] = true
      assign.Global => {
        if placed.exported and wanted.default_symver { version[key] = default_name(wanted) }
      }
      assign.Versioned(which, hidden_bit) => {
        if placed.exported {
          version[key] = definition_name(done.definitions, which)
          hidden[key] = hidden_bit
        }
      }
    }
    let base = name_base(symbol.name)
    let hit = if has_suffix(symbol.name) {
      matcher.listed_wild(compiled, base, symbol.demangled)
    } else {
      matcher.listed(compiled, base, symbol.demangled)
    }
    if hit { listed[key] = true }
  }
  var warnings: List[Str] = []
  if !wanted.undefined_version {
    for item in done.unmatched {
      warnings += [f"{item.source}: cannot assign version `{item.version}` to symbol `{item.name}`: symbol not found"]
    }
  }
  Ok(Applied(
    definitions: [definition.name for definition in done.definitions],
    exported: exported,
    version: version,
    hidden: hidden,
    localized: localized,
    listed: listed,
    warnings: warnings,
  ))
}
