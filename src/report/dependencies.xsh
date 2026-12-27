##! What `--print-dependencies` reports and what `--dependency-file` writes.
##! Donor: mold elf/passes.rs `print_dependencies` and `write_dependency_file`.

use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.io.inputs
use src.linker.versioning
use src.report.paths
use src.version.names as symnames

const LINKER = "<linker>"

# The comment header, including the blank line that follows it.
pure header() -> List[Str] {
  [
    "# This is an output of the mold linker's --print-dependencies option.",
    "#",
    "# Each line consists of 4 fields, <section1>, <section2>, <symbol-type> and",
    "# <symbol>, separated by tab characters. It indicates that <section1> depends",
    "# on <section2> to use <symbol>. <symbol-type> is either \"u\" or \"w\" for",
    "# regular undefined or weak undefined, respectively.",
    "#",
    "# If you want to obtain dependency information per function granularity,",
    "# compile source files with the -ffunction-sections compiler flag.",
    "",
  ]
}

pure display(unit: object.Object) -> Str {
  paths.label(unit.name)
}

pure section_display(unit: object.Object, section: object.Section) -> Str {
  f"{display(unit)}:({section.name})"
}

# The section a definition is in, or its file when the definition has no input section in an ordinary object.
pure target_display(resolution: plan.Resolution, site: plan.Site) -> Str {
  let unit = resolution.objects[site.object]
  let table = unit.symbols
  let tag = object.symbol_place_tag(table, site.symbol)
  if tag == object.PLACE_IN_SECTION {
    if unit.name == LINKER { return display(unit) }
    let index = table.sections[site.symbol]
    if index < unit.sections.len() { return section_display(unit, unit.sections[index]) }
    return display(unit)
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[site.symbol]
    let subsections = table.subsections
    let index = if subsections != null { subsections[site.symbol] } else { -1 }
    if owner < 0 or owner >= resolution.objects.len() { return display(unit) }
    if resolution.objects[owner].name == LINKER { return display(unit) }
    if index < resolution.objects[owner].sections.len() {
      let moved = resolution.objects[owner]
      return section_display(moved, moved.sections[index])
    }
  }
  display(unit)
}

# The library that supplies a name, when one does.
pure import_target(name: Str, libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> Str? {
  if libraries.is_empty() { return null }
  let binding = versioning.resolve_import(name, libraries, objects)
  if let index = binding.library {
    if index >= 0 and index < libraries.len() { return paths.label(libraries[index].path) }
  }
  null
}

# Where a reference resolves for the report: an input definition's section or file, the shared library that supplies
# an import, or the linker's own object for a symbol no input defines.
pure site_target(resolution: plan.Resolution, site: plan.Site, name: Str, libraries: List[inputs.DynamicInput]) -> Str {
  let unit = resolution.objects[site.object]
  if unit.name == LINKER {
    if let target = import_target(name, libraries, resolution.objects) { return target }
    return display(unit)
  }
  target_display(resolution, site)
}

# The first input object that refers to a name nothing defines, which the donor names when a shared library refers
# to the same unresolved symbol.
pure unresolved_holder(resolution: plan.Resolution, key: Str) -> object.Object? {
  for unit in resolution.objects {
    if unit.name == LINKER { continue }
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if object.symbol_undefined(table, index) and symnames.symbol_key_at(table, index) == key { return unit }
    }
  }
  null
}

# The target of a shared library's undefined reference, or null when no kept file supplies it.
pure library_reference_target(resolution: plan.Resolution, key: Str, own: Int, libraries: List[inputs.DynamicInput]) -> Str? {
  match resolution.sites.get(key) {
    Ok(site) => {
      let unit = resolution.objects[site.object]
      if unit.name != LINKER { return target_display(resolution, site) }
    }
    Err(_) => ()
  }
  if !libraries.is_empty() {
    let binding = versioning.resolve_import(key, libraries, resolution.objects)
    if let index = binding.library {
      if index != own and index >= 0 and index < libraries.len() { return paths.label(libraries[index].path) }
    }
  }
  if let holder = unresolved_holder(resolution, key) { return display(holder) }
  null
}

## The lines of `--print-dependencies`: the comment header, then one line per input section and referenced definition
## in another file, then one per shared library reference. References repeated in one input section appear once.
export pure lines(resolution: plan.Resolution, libraries: List[inputs.DynamicInput] = []) -> List[Str] {
  var out = header()
  for object_index, unit in resolution.objects {
    if unit.name == LINKER { continue }
    let table = unit.symbols
    let symbol_count = object.symbol_count(table)
    for section_index, entries in unit.relocations {
      let count = object.relocation_count(entries)
      if count == 0 or section_index >= unit.sections.len() { continue }
      let section = unit.sections[section_index]
      if section.kind == abi.SHT_NULL { continue }
      var visited: Map[Bool] = {}
      let entry_kinds = entries.kinds
      let entry_symbols = entries.symbols
      for entry_index in range(count) {
        let symbol_index = entry_symbols[entry_index]
        if entry_kinds[entry_index] == 0 or symbol_index < unit.first_global or symbol_index >= symbol_count { continue }
        if !object.symbol_undefined(table, symbol_index) { continue }
        let name = table.names[symbol_index]
        match resolution.sites.get(name) {
          Ok(site) => {
            if site.object == object_index or site.object >= resolution.objects.len() { continue }
            if name in visited { continue }
            visited[name] = true
            let bind_code = object.symbol_bind(table, symbol_index)
            let kind = if bind_code == abi.STB_WEAK { "w" } else { "u" }
            out += [f"{section_display(unit, section)}\t{site_target(resolution, site, name, libraries)}\t{kind}\t{name}"]
          }
          Err(_) => ()
        }
      }
    }
  }
  for own, input in libraries {
    let source = paths.label(input.path)
    for symbol in input.library.symbols {
      if !symbol.undefined { continue }
      let key = if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
      let target = library_reference_target(resolution, key, own, libraries)
      if target == null { continue }
      let kind = if symbol.bind == abi.STB_WEAK { "w" } else { "u" }
      out += [f"{source}\t{target ?? ""}\t{kind}\t{symbol.name}"]
    }
  }
  out
}

## The lines of `--dependency-file`: the rule for the output, then one empty rule for every opened input file. Input
## files are normalized and appear in sorted order, once each.
export pure dependency_file(output: Str, opened: List[Str]) -> List[Str] {
  var seen: Map[Bool] = {}
  var deps: List[Str] = []
  for name in opened |> sort() {
    let path = paths.clean(name)
    if path in seen { continue }
    seen[path] = true
    deps += [path]
  }
  var rule = f"{output}:"
  for path in deps { rule += " " + path }
  var lines = [rule]
  for path in deps {
    lines += ["", f"{path}:"]
  }
  lines
}
