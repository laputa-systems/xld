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

# An import is weak only when every object reference to it is weak.
pure import_bind(reference: Str, objects: List[object.Object], fallback: Int) -> Int {
  var found = false
  var weak = true
  for unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined and symbol.name == reference {
        found = true
        if symbol.bind != abi.STB_WEAK { weak = false }
      }
    }
  }
  if !found { return fallback }
  if weak { abi.STB_WEAK } else { abi.STB_GLOBAL }
}

## Resolves an imported reference to its library symbol and table binding. A reference with a version suffix binds to
## that version; an unversioned reference binds to an unversioned symbol or a default-versioned one.
export pure resolve_import(reference: Str, libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> ImportBinding {
  let name = symnames.base(reference)
  let version = reference_version(reference)
  for input_index, input in libraries {
    for symbol_index, symbol in input.library.symbols {
      if symbol.undefined or symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      if symbol.name != name { continue }
      let matched = if version == "" { symbol.version == "" or symbol.default_version } else { symbol.version == version }
      if !matched { continue }
      let binding = if symbol.version_index > 1 {
        vtable.Needed(library_name(input), symbol.version, symbol.version_index)
      } else {
        vtable.Plain
      }
      return ImportBinding(id: f"i:{input_index}:{symbol_index}", name: name, binding: binding, bind: import_bind(reference, objects, symbol.bind), kind: symbol.kind, visibility: 0, library: input_index, variant_pcs: symbol.variant_pcs)
    }
  }
  var bind = abi.STB_GLOBAL
  var kind = 0
  var visibility = 0
  var variant_pcs = false
  var found = false
  for unit in objects {
    if found { break }
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined and symbol.name == reference {
        bind = symbol.bind
        kind = symbol.kind
        visibility = symbol.visibility
        variant_pcs = symbol.variant_pcs
        found = true
        break
      }
    }
  }
  ImportBinding(id: f"u:{reference}", name: name, binding: vtable.Undef, bind: bind, kind: kind, visibility: visibility, variant_pcs: variant_pcs)
}

pure default_name(wanted: request.Request) -> Str {
  if let soname = wanted.soname { soname } else { base_name(wanted.output) }
}

## The name of the base entry of `.gnu.version_d`: the soname, else the output file name.
export pure verdef_base(wanted: request.Request) -> Str {
  default_name(wanted)
}

pure place_of(symbol: object.Symbol) -> Int {
  match symbol.place {
    object.InSection(index) => index * 4294967296 + symbol.value,
    else => 0
  }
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
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      guard let site = sites.get(symbol.name) else { continue }
      if site.object != object_index or site.symbol != index { continue }
      let hidden = symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN
      let raw_name = symnames.raw(symbol)
      symbols += [assign.Symbol(
        name: raw_name,
        demangled: demangled(raw_name),
        file: unit.name,
        object: object_index,
        place: place_of(symbol),
        hidden: hidden,
        is_func: symbol.kind == STT_FUNC or symbol.kind == STT_GNU_IFUNC,
        exclude_libs: from_excluded_archive(unit.name, exclude_libs),
        referenced_by_shared: raw_name in referenced or symbol.name in referenced,
      )]
      weak += [symbol.bind == abi.STB_WEAK]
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

## Decides versions and exports for the definitions of objects that won resolution. Anything the scripts decide is
## checked here: an invalid pattern or a `.symver` name whose version is undefined fails the link.
export pure apply(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], wanted: request.Request, sources: Sources) -> Result[Applied, failure.LinkError] {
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
