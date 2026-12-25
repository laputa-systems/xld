##! What `--trace` and `--trace-symbol` report while files and symbols are read and kept.
##! Donor: mold elf/reader.rs, elf/passes.rs `mark_live_file` and `claim_unresolved_symbols`.

use src.archive.reader
use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.report.paths
use src.resolve.select as selection

const LINKER = "<linker>"

# Whether an archive member is a relocatable object, the only kind of member the donor traces.
pure relocatable_object(data: Bytes) -> Bool {
  data.len() >= 20 and data.starts_with(b"\x7fELF") and data.byte_at(16) == 1 and data.byte_at(17) == 0
}

## The lines of `--trace`: one for every object read, in command-line order, including archive members the link does
## not use. An archive contributes one line per member object, labelled `archive(member)`.
export pure file_lines(sources: List[selection.Source]) -> Result[List[Str], failure.LinkError] {
  var lines: List[Str] = []
  for source in sources {
    if source.data.starts_with(b"!<arch>\n") or source.data.starts_with(b"!<thin>\n") {
      for member in reader.members(source.name, source.data)? {
        var contents = member.data
        if member.external {
          match source.external.get(member.name) {
            Ok(found) => contents = found
            Err(_) => contents = b""
          }
        }
        if !relocatable_object(contents) { continue }
        let label = selection.archive_label(source.name, source.data, member.name)
        lines += [f"trace: {paths.label(label)}"]
      }
      continue
    }
    lines += [f"trace: {paths.label(source.name)}"]
  }
  Ok(lines)
}

# A file is a root when selection left it live, or when the command line names a definition in it (`-u`, the entry
# point, an alias target, --require-defined).
pure roots_of(objects: List[object.Object], roots: List[Bool], rooted: List[Str]) -> List[Bool] {
  var named: Map[Bool] = {}
  for name in rooted { named[name] = true }
  var result: List[Bool] = []
  for index, unit in objects {
    var live = index < roots.len() and roots[index]
    if !live and unit.name != LINKER and !named.is_empty() {
      for symbol in unit.symbols[unit.first_global..] {
        if symbol.name in named and !(symbol.place is object.Undefined) {
          live = true
          break
        }
      }
    }
    result += [live]
  }
  result
}

# Each name's chosen definition among the selected objects, for tracing: a strong definition beats a weak one and the
# first of equal strength wins. Unlike symbol resolution, duplicates are not an error here; the duplicate check runs
# after COMDAT selection.
pure sites_of(objects: List[object.Object]) -> Map[plan.Site] {
  var sites: Map[plan.Site] = {}
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.place is object.Undefined or symbol.place is object.Common { continue }
      match sites.get(symbol.name) {
        Ok(known) => {
          if symbol.bind == abi.STB_WEAK { continue }
          let earlier = objects[known.object].symbols[known.symbol]
          if earlier.bind != abi.STB_WEAK { continue }
          sites[symbol.name] = plan.Site(object: object_index, symbol: index)
        }
        Err(_) => sites[symbol.name] = plan.Site(object: object_index, symbol: index)
      }
    }
  }
  sites
}

## The `--trace-symbol` lines that the reachability walk prints: for every named symbol in every reachable file a
## definition, weak reference or reference line, and the line naming the file a reference keeps. Files are walked
## from the roots in input order, depth first.
export pure symbol_lines(objects: List[object.Object], roots: List[Bool], traced: List[Str], rooted: List[Str]) -> List[Str] {
  let count = objects.len()
  let sites = sites_of(objects)
  var wanted: Map[Bool] = {}
  for name in traced { wanted[name] = true }
  var reachable = roots_of(objects, roots, rooted)
  var started: List[Bool] = [false for _ in range(count)]
  var lines: List[Str] = []
  for root in range(count) {
    if !reachable[root] or started[root] { continue }
    var stack = [root]
    while !stack.is_empty() {
      let at = stack[stack.len() - 1]
      stack = stack[0..stack.len() - 1]
      if started[at] { continue }
      started[at] = true
      let unit = objects[at]
      if unit.name == LINKER { continue }
      let file = paths.label(unit.name)
      var found: List[Int] = []
      for index in range(unit.first_global, unit.symbols.len()) {
        let symbol = unit.symbols[index]
        let is_traced = symbol.name in wanted
        if is_traced {
          if !(symbol.place is object.Undefined) {
            lines += [f"trace-symbol: {file}: definition of {symbol.name}"]
          } else if symbol.bind == abi.STB_WEAK {
            lines += [f"trace-symbol: {file}: weak reference to {symbol.name}"]
          } else {
            lines += [f"trace-symbol: {file}: reference to {symbol.name}"]
          }
        }
        let undefined = symbol.place is object.Undefined
        let common = symbol.place is object.Common
        let pulls = (undefined and symbol.bind != abi.STB_WEAK) or common
        if !pulls { continue }
        match sites.get(symbol.name) {
          Ok(site) => {
            if site.object >= count or site.object == at or reachable[site.object] { continue }
            reachable[site.object] = true
            found += [site.object]
            if is_traced {
              lines += [f"trace-symbol: {file} keeps {paths.label(objects[site.object].name)} for {symbol.name}"]
            }
          }
          Err(_) => ()
        }
      }
      var position = found.len()
      while position > 0 {
        position -= 1
        stack += [found[position]]
      }
    }
  }
  lines
}

## The `--trace-symbol` lines for names nothing defines: the first file that refers to each unresolved name reports
## it, as a weak unresolved reference when the symbol is weak.
export pure unresolved_lines(resolution: plan.Resolution, traced: List[Str]) -> List[Str] {
  var wanted: Map[Bool] = {}
  for name in traced { wanted[name] = true }
  var reported: Map[Bool] = {}
  var lines: List[Str] = []
  for unit in resolution.objects {
    if unit.name == LINKER { continue }
    let file = paths.label(unit.name)
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if !(symbol.place is object.Undefined) { continue }
      if symbol.name in resolution.sites or symbol.name in reported or symbol.name not in wanted { continue }
      reported[symbol.name] = true
      if symbol.bind == abi.STB_WEAK {
        lines += [f"trace-symbol: {file}: unresolved weak symbol {symbol.name}"]
      } else {
        lines += [f"trace-symbol: {file}: unresolved symbol {symbol.name}"]
      }
    }
  }
  lines
}
