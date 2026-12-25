##! Symbol versions in a dynamic output: which symbols are exported at which version, which versions the output
##! defines, and which library version an import binds to. Donor: mold elf/passes.rs `apply_version_script`,
##! `parse_symbol_version`, `mark_dynamic_symbols`, `should_export` and `check_symbol_version_conflicts`.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.demangle.demangle
use src.dynamic.versions
use src.emit.separate_debug
use src.io.inputs
use src.version.assign
use src.version.names as symnames

## The version scripts and dynamic lists read for a link.
export type Config = {scripts: List[assign.Script] = [], lists: List[assign.Listing] = []}

## One exported dynamic symbol. version is its table binding (Plain or Defined).
export type Export = {
  id: Str,
  name: Str,
  symbol: object.Symbol,
  object: Int,
  symbol_index: Int,
  version: versions.Binding,
}

## What versioning decides for the dynamic output.
export type Setup = {
  exports: List[Export],
  exported_sites: Map[Bool],
  definitions: List[Str],
  soname: Str,
  default_name: Str,
}

## The key of a definition site in exported_sites and the identity of its dynamic symbol.
export pure site_key(object_index: Int, symbol_index: Int) -> Str {
  f"{object_index}:{symbol_index}"
}

## The identity of a definition site's dynamic symbol.
export pure export_id(object_index: Int, symbol_index: Int) -> Str {
  f"o:{object_index}:{symbol_index}"
}

## Where a library input's name in DT_NEEDED and in version needs comes from: its DT_SONAME, or the path given on the
## command line, or the file name when -l searched for it.
export pure library_name(input: inputs.DynamicInput) -> Str {
  if input.library.soname != null {
    let named = input.library.soname ?? ""
    if named != "" { return named }
  }
  if input.searched {
    let base = separate_debug.base_name(input.path)
    if base != "" { return base }
  }
  input.path
}

# The version asked for by a reference key, or "" for an unversioned one.
pure reference_version(key: Str) -> Str {
  let suffix = symnames.suffix(key)
  if suffix == "" or suffix == "@" { return "" }
  if suffix.starts_with("@@") { suffix.byte_slice(2) } else { suffix.byte_slice(1) }
}

# The output file's base name, the fallback soname of a base version definition.
pure output_base(wanted: request.Request) -> Str {
  separate_debug.base_name(wanted.output)
}

pure named_soname(wanted: request.Request) -> Str {
  let given = wanted.soname ?? ""
  if given != "" { given } else { output_base(wanted) }
}

# Whether an object symbol comes from an archive --exclude-libs hides.
pure from_excluded_archive(unit_name: Str, patterns: List[Str]) -> Bool {
  if patterns.is_empty() { return false }
  var container = ""
  for index in range(unit_name.byte_len()) {
    if (unit_name.byte_at(index) ?? 0) == 40 { container = unit_name.byte_slice(0, index); break }
  }
  if container == "" or !unit_name.ends_with(")") { return false }
  if "ALL" in patterns { return true }
  let base = separate_debug.base_name(container)
  container in patterns or base in patterns
}

# One definition that won resolution, in the order of the assign input list.
type Candidate = {object: Int, symbol: Int, file: Str, name: Str, place: Int, hidden: Bool, is_func: Bool, exclude_libs: Bool, referenced_by_shared: Bool}

pure place_key(unit: object.Object, object_index: Int, symbol: object.Symbol) -> Str {
  match symbol.place {
    object.Absolute => f"{object_index}:abs:{symbol.value}"
    object.InSection(section) => f"{object_index}:sec:{section}:{symbol.value}"
    object.InObject(owner, section) => f"{object_index}:obj:{owner}:{section}:{symbol.value}"
    else => f"{object_index}:other:{symbol.value}"
  }
}

pure references_by_shared(libraries: List[inputs.DynamicInput]) -> Map[Bool] {
  var keys: Map[Bool] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined {
        let key = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
        keys[key] = true
      }
    }
  }
  keys
}

pure referenced_by(symbol: object.Symbol, sharp: Map[Bool]) -> Bool {
  if symbol.name in sharp { return true }
  if symbol.suffix.starts_with("@@") and f"{symbol.name}@{symbol.suffix.byte_slice(2)}" in sharp { return true }
  false
}

pure demangled_of(base_name: Str) -> Str? {
  if !base_name.starts_with("_Z") { return null }
  let text = demangle.demangle_cpp(base_name)
  if text == base_name { null } else { text }
}

pure binding_of(slot: assign.Slot, by_index: Map[Str], default_symver: Bool, default_name: Str) -> Result[versions.Binding, failure.LinkError] {
  match slot {
    assign.Local => Ok(versions.Plain)
    assign.Global => if default_symver { Ok(versions.Defined(default_name, false)) } else { Ok(versions.Plain) }
    assign.Versioned(index, hidden) => {
      match by_index.get(f"{index}") {
        Ok(version) => Ok(versions.Defined(version, hidden))
        Err(_) => Err(failure.malformed("<linker>", f"symbol version index {index} is not defined"))
      }
    }
  }
}

## Decides the version and export of every winning definition, and builds the export entries.
export pure setup(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], kind: request.OutputKind, wanted: request.Request, config: Config) -> Result[Setup, failure.LinkError] {
  let shared = kind == request.Shared
  let default_name = if wanted.default_symver { named_soname(wanted) } else { "" }
  let sharp = references_by_shared(libraries)
  var candidates: List[Candidate] = []
  var assign_symbols: List[assign.Symbol] = []
  var places: Map[Int] = {}
  var place_count = 0
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      let defining = sites.get(symnames.symbol_key(symbol))
      guard let site = defining else { continue }
      if site.object != object_index or site.symbol != index { continue }
      let place_text = place_key(unit, object_index, symbol)
      var place = place_count
      match places.get(place_text) {
        Ok(known) => place = known
        Err(_) => {
          places[place_text] = place_count
          place_count += 1
        }
      }
      let raw_name = symnames.raw(symbol)
      let base_name = symnames.base(raw_name)
      candidates += [Candidate(
        object: object_index, symbol: index, file: unit.name, name: raw_name, place: place,
        hidden: symbol.visibility == 1 or symbol.visibility == 2,
        is_func: symbol.kind == 2,
        exclude_libs: from_excluded_archive(unit.name, wanted.exclude_libs),
        referenced_by_shared: referenced_by(symbol, sharp),
      )]
      assign_symbols += [assign.Symbol(
        name: raw_name, demangled: demangled_of(base_name), file: unit.name, object: object_index, place: place,
        hidden: symbol.visibility == 1 or symbol.visibility == 2,
        is_func: symbol.kind == 2,
        exclude_libs: from_excluded_archive(unit.name, wanted.exclude_libs),
        referenced_by_shared: referenced_by(symbol, sharp),
      )]
    }
  }
  var foreign: List[Str] = []
  for input in libraries {
    for symbol in input.library.symbols {
      if !symbol.undefined { foreign += [symnames.base(symbol.name)] }
    }
  }
  let versions = if wanted.default_symver { [default_name] } else { [] }
  let options = assign.Options(
    shared: shared, export_dynamic: wanted.export_dynamic, dynamic_list_data: wanted.dynamic_list_data,
    versions: versions, foreign: foreign,
  )
  let decision = assign.assign(config.scripts, config.lists, assign_symbols, options)?
  let definitions = [item.name for item in decision.definitions]
  var by_index: Map[Str] = {}
  for item in decision.definitions { by_index[f"{item.index}"] = item.name }

  if !wanted.allow_multiple_definition {
    var default_files: Map[Str] = {}
    for index, candidate in candidates {
      let placed = decision.symbols[index]
      if !placed.exported { continue }
      let symbol = objects[candidate.object].symbols[candidate.symbol]
      if symbol.bind == abi.STB_WEAK { continue }
      match placed.slot {
        assign.Versioned(version, false) => {
          let key = f"{symnames.base(candidate.name)}|{version}"
          if key not in default_files { default_files[key] = candidate.file }
        }
        else => ()
      }
    }
    for index, candidate in candidates {
      let placed = decision.symbols[index]
      if !placed.exported { continue }
      let symbol = objects[candidate.object].symbols[candidate.symbol]
      if symbol.bind == abi.STB_WEAK { continue }
      match placed.slot {
        assign.Versioned(version, true) => {
          let key = f"{symnames.base(candidate.name)}|{version}"
          match default_files.get(key) {
            Ok(other_file) => return Err(failure.LinkError.Report(lines: [f"duplicate symbol: {candidate.file}: {other_file}: {candidate.name}"]))
            Err(_) => ()
          }
        }
        else => ()
      }
    }
  }

  var exports: List[Export] = []
  var exported_sites: Map[Bool] = {}
  for index, candidate in candidates {
    let placed = decision.symbols[index]
    if !placed.exported { continue }
    let symbol = objects[candidate.object].symbols[candidate.symbol]
    let version = binding_of(placed.slot, by_index, wanted.default_symver, default_name)?
    exports += [Export(
      id: export_id(candidate.object, candidate.symbol), name: symnames.base(candidate.name),
      symbol: symbol, object: candidate.object, symbol_index: candidate.symbol, version: version,
    )]
    exported_sites[site_key(candidate.object, candidate.symbol)] = true
  }
  Ok(Setup(
    exports: exports, exported_sites: exported_sites, definitions: definitions,
    soname: named_soname(wanted), default_name: default_name,
  ))
}

type LibrarySymbol = {input: Int, index: Int}

pure find_definition(libraries: List[inputs.DynamicInput], name: Str, version: Str) -> LibrarySymbol? {
  for input_index, input in libraries {
    for symbol_index, symbol in input.library.symbols {
      if symbol.undefined or symbol.visibility == 1 or symbol.visibility == 2 { continue }
      if symbol.name != name { continue }
      if version == "" {
        if symbol.version == "" or symbol.default_version { return LibrarySymbol(input: input_index, index: symbol_index) }
      } else {
        if symbol.version == version and (symbol.default_version or symbol.hidden) {
          return LibrarySymbol(input: input_index, index: symbol_index)
        }
      }
    }
  }
  null
}

## Where an imported reference binds: a shared library symbol, or an absent name with its object's binding.
export type Target = {id: Str, name: Str, binding: versions.Binding, bind: Int, kind: Int, visibility: Int}

## Resolves an imported reference to its library symbol and table binding.
export pure resolve_import(reference: Str, libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> Target {
  let name = symnames.base(reference)
  let version = reference_version(reference)
  if let found = find_definition(libraries, name, version) {
    let input = libraries[found.input]
    let symbol = input.library.symbols[found.index]
    let binding = if symbol.version == "" { versions.Undef } else { versions.Needed(library_name(input), symbol.version, symbol.version_index) }
    return Target(id: f"i:{found.input}:{found.index}", name: name, binding: binding, bind: symbol.bind, kind: symbol.kind, visibility: 0)
  }
  var bind = abi.STB_GLOBAL
  var kind = 0
  var visibility = 0
  var found_undefined = false
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if found_undefined { break }
      if symbol.place is object.Undefined and symnames.symbol_key(symbol) == reference {
        bind = symbol.bind
        kind = symbol.kind
        visibility = symbol.visibility
        found_undefined = true
      }
    }
  }
  Target(id: f"u:{reference}", name: name, binding: versions.Undef, bind: bind, kind: kind, visibility: visibility)
}
