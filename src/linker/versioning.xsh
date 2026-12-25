##! Applies version scripts and dynamic lists to a link. The definitions of input objects that won resolution become
##! the symbols src.version.assign decides; what it decides is what src.linker.dynamicout writes to the dynamic tables
##! and what src.emit.symbols writes local in the symbol table.

use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.demangle.demangle
use src.io.inputs as inputs
use src.version.assign
use src.version.matcher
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

const STV_INTERNAL = 1
const STV_HIDDEN = 2
const STT_FUNC = 2
const STT_GNU_IFUNC = 10

pure name_base(name: Str) -> Str {
  for index in range(name.byte_len()) {
    if (name.byte_at(index) ?? 0) == 64 { return name.byte_slice(0, index) }
  }
  name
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

pure default_name(wanted: request.Request) -> Str {
  let soname = wanted.soname ?? ""
  if soname != "" { soname } else { base_name(wanted.output) }
}

## The name of the base entry of `.gnu.version_d`: the soname, else the output file name.
export pure verdef_base(wanted: request.Request) -> Str {
  default_name(wanted)
}

# Two symbols of one object that share a place are one definition, as `.symver` makes them.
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
    for symbol in input.library.symbols { names[symbol.name] = true }
  }
  names
}

pure collect(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput]) -> List[assign.Symbol] {
  let referenced = referenced_names(libraries)
  var result: List[assign.Symbol] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      guard let site = sites.get(symbol.name) else { continue }
      if site.object != object_index or site.symbol != index { continue }
      let hidden = symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN
      result += [assign.Symbol(
        name: symbol.name,
        demangled: demangled(symbol.name),
        file: unit.name,
        object: object_index,
        place: place_of(symbol),
        hidden: hidden,
        is_func: symbol.kind == STT_FUNC or symbol.kind == STT_GNU_IFUNC,
        exclude_libs: false,
        referenced_by_shared: symbol.name in referenced,
      )]
    }
  }
  result
}

pure definition_name(definitions: List[assign.Definition], index: Int) -> Str {
  for definition in definitions {
    if definition.index == index { return definition.name }
  }
  ""
}

## Decides versions and exports for the definitions of objects that won resolution. Anything the scripts decide is
## checked here: an invalid pattern or a `.symver` name whose version is undefined fails the link.
export pure apply(objects: List[object.Object], sites: Map[plan.Site], libraries: List[inputs.DynamicInput], wanted: request.Request, sources: Sources) -> Result[Applied, failure.LinkError] {
  let symbols = collect(objects, sites, libraries)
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
    exported[symbol.name] = placed.exported
    match placed.slot {
      assign.Local => localized[symbol.name] = true
      assign.Global => {
        if placed.exported and wanted.default_symver { version[symbol.name] = default_name(wanted) }
      }
      assign.Versioned(which, hidden_bit) => {
        if placed.exported {
          version[symbol.name] = definition_name(done.definitions, which)
          hidden[symbol.name] = hidden_bit
        }
      }
    }
    let base = name_base(symbol.name)
    let hit = if has_suffix(symbol.name) {
      matcher.listed_wild(compiled, base, symbol.demangled)
    } else {
      matcher.listed(compiled, base, symbol.demangled)
    }
    if hit { listed[symbol.name] = true }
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
