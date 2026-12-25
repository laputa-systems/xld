##! What `--print-dependencies` reports and what `--dependency-file` writes.
##! Donor: mold elf/passes.rs `print_dependencies` and `write_dependency_file`.

use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.report.paths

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
  let symbol = unit.symbols[site.symbol]
  match symbol.place {
    object.InSection(index) => {
      if index < unit.sections.len() { return section_display(unit, unit.sections[index]) }
      display(unit)
    }
    object.InObject(owner, index) => {
      if owner == resolution.objects.len() - 1 { return display(unit) }
      if owner < resolution.objects.len() and index < resolution.objects[owner].sections.len() {
        let moved = resolution.objects[owner]
        return section_display(moved, moved.sections[index])
      }
      display(unit)
    }
    else => display(unit)
  }
}

## The lines of `--print-dependencies`: the comment header, then one line per input section and referenced definition
## in another file. References repeated in one section appear once.
export pure lines(resolution: plan.Resolution) -> List[Str] {
  var out = header()
  for object_index, unit in resolution.objects {
    if unit.name == LINKER { continue }
    for section_index, entries in unit.relocations {
      if entries.is_empty() or section_index >= unit.sections.len() { continue }
      let section = unit.sections[section_index]
      if section.kind == abi.SHT_NULL { continue }
      var visited: Map[Bool] = {}
      for entry in entries {
        if entry.kind == 0 or entry.symbol < unit.first_global or entry.symbol >= unit.symbols.len() { continue }
        let symbol = unit.symbols[entry.symbol]
        if !(symbol.place is object.Undefined) { continue }
        let defining = resolution.sites.get(symbol.name)
        match defining {
          Ok(site) => {
            if site.object == object_index or site.object >= resolution.objects.len() { continue }
            if symbol.name in visited { continue }
            visited[symbol.name] = true
            let kind = if symbol.bind == abi.STB_WEAK { "w" } else { "u" }
            out += [f"{section_display(unit, section)}\t{target_display(resolution, site)}\t{kind}\t{symbol.name}"]
          }
          Err(_) => ()
        }
      }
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
