##! What `--trace` and `--trace-symbol` report while files and symbols are read and kept.
##! Donor: mold elf/reader.rs, elf/passes.rs `mark_live_file` and `claim_unresolved_symbols`.

use src.archive.reader
use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.elf.shared as shared
use src.io.inputs
use src.report.paths
use src.resolve.select as selection
use src.version.names as symnames

const LINKER = "<linker>"
const STV_INTERNAL = 1
const STV_HIDDEN = 2

# Whether an archive member is a relocatable object, the only kind of member the donor traces.
pure relocatable_object(data: Bytes) -> Bool {
  data.len() >= 20 and data.starts_with(b"\x7fELF") and data.byte_at(16) == 1 and data.byte_at(17) == 0
}

# One input's trace line group in command-line order.
type TracedFile = {order: Int, seq: Int, lines: List[Str]}

pure source_lines(source: selection.Source) -> Result[List[Str], failure.LinkError] {
  var lines: List[Str] = []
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
    return Ok(lines)
  }
  lines += [f"trace: {paths.label(source.name)}"]
  Ok(lines)
}

## The lines of `--trace`: one for every object and shared library read, in command-line order, including archive
## members the link does not use. An archive contributes one line per member object, labelled `archive(member)`.
export pure file_lines(sources: List[selection.Source], libraries: List[inputs.DynamicInput] = []) -> Result[List[Str], failure.LinkError] {
  var entries: List[TracedFile] = []
  var seq = 0
  for source in sources {
    entries += [TracedFile(order: source.order, seq: seq, lines: source_lines(source)?)]
    seq += 1
  }
  for input in libraries {
    entries += [TracedFile(order: input.order, seq: seq, lines: [f"trace: {paths.label(input.path)}"])]
    seq += 1
  }
  var lines: List[Str] = []
  for entry in entries |> sort-by .seq |> sort-by .order {
    lines += entry.lines
  }
  Ok(lines)
}

# A file is a root when selection left it live, or when the command line names a definition in it (`-u`, the entry
# point, an alias target, --require-defined). A shared library is a root when it was not named under `--as-needed`, or
# when it defines such a name.
pure roots_of(objects: List[object.Object], roots: List[Bool], rooted: List[Str]) -> List[Bool] {
  var named: Map[Bool] = {}
  for name in rooted { named[name] = true }
  var result: List[Bool] = []
  for index, unit in objects {
    var live = index < roots.len() and roots[index]
    if !live and unit.name != LINKER and !named.is_empty() {
      let table = unit.symbols
      for index in range(unit.first_global, object.symbol_count(table)) {
        if table.names[index] in named and !object.symbol_undefined(table, index) {
          live = true
          break
        }
      }
    }
    result += [live]
  }
  result
}

pure library_roots(libraries: List[inputs.DynamicInput], rooted: List[Str]) -> List[Bool] {
  var named: Map[Bool] = {}
  for name in rooted { named[name] = true }
  var result: List[Bool] = []
  for input in libraries {
    var live = !input.as_needed
    if !live and !named.is_empty() {
      for symbol in input.library.symbols {
        if symbol.undefined { continue }
        let key = shared_key(symbol)
        if symbol.name in named or key in named {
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if object.symbol_undefined(table, index) or object.symbol_common(table, index) { continue }
      let key = symnames.symbol_key_at(table, index)
      match sites.get(key) {
        Ok(known) => {
          if object.symbol_bind(table, index) == abi.STB_WEAK { continue }
          let earlier = objects[known.object].symbols
          if object.symbol_bind(earlier, known.symbol) != abi.STB_WEAK { continue }
          sites[key] = plan.Site(object: object_index, symbol: index)
        }
        Err(_) => sites[key] = plan.Site(object: object_index, symbol: index)
      }
    }
  }
  sites
}

# The key a dynamic symbol defines or requires: `foo@VER` when it carries a version, else `foo`.
pure shared_key(symbol: shared.Symbol) -> Str {
  if symbol.version == "" { symbol.name } else { symbol.name + "@" + symbol.version }
}

pure exported(symbol: shared.Symbol) -> Bool {
  if symbol.undefined { return false }
  if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { return false }
  symbol.bind == abi.STB_GLOBAL or symbol.bind == abi.STB_WEAK
}

# Each exported name a shared library defines, mapped to its library index; the first library wins.
pure library_definitions(libraries: List[inputs.DynamicInput]) -> Map[Int] {
  var found: Map[Int] = {}
  for index, input in libraries {
    for symbol in input.library.symbols {
      if !exported(symbol) { continue }
      let key = shared_key(symbol)
      if key not in found { found[key] = index }
      if symbol.default_version and symbol.name not in found { found[symbol.name] = index }
    }
  }
  found
}

pure traced_shared(name: Str, version: Str, wanted: Map[Bool]) -> Bool {
  if name in wanted { return true }
  version != "" and f"{name}@{version}" in wanted
}

# The node a name resolves to: an object index below count, or count plus a library index. Objects win over libraries.
pure target_of(name: Str, sites: Map[plan.Site], definitions: Map[Int], count: Int) -> Int? {
  match sites.get(name) {
    Ok(site) => { return site.object }
    Err(_) => ()
  }
  match definitions.get(name) {
    Ok(index) => { return count + index }
    Err(_) => ()
  }
  null
}

pure node_label(objects: List[object.Object], libraries: List[inputs.DynamicInput], node: Int) -> Str {
  if node < objects.len() { return paths.label(objects[node].name) }
  paths.label(libraries[node - objects.len()].path)
}

## The `--trace-symbol` lines that the reachability walk prints: for every named symbol in every reachable file a
## definition, weak reference or reference line, and the line naming the file a reference keeps. Files are walked
## from the roots in input order, depth first.
export pure symbol_lines(objects: List[object.Object], roots: List[Bool], traced: List[Str], rooted: List[Str], libraries: List[inputs.DynamicInput] = []) -> List[Str] {
  let count = objects.len()
  let total = count + libraries.len()
  let sites = sites_of(objects)
  let definitions = library_definitions(libraries)
  var wanted: Map[Bool] = {}
  for name in traced { wanted[name] = true }
  var reachable = roots_of(objects, roots, rooted)
  reachable += library_roots(libraries, rooted)
  var started: List[Bool] = [false for _ in range(total)]
  var lines: List[Str] = []
  for root in range(total) {
    if !reachable[root] or started[root] { continue }
    var stack = [root]
    while !stack.is_empty() {
      let at = stack[stack.len() - 1]
      stack = stack[0..stack.len() - 1]
      if started[at] { continue }
      started[at] = true
      var found: List[Int] = []
      if at < count {
        let unit = objects[at]
        if unit.name != LINKER {
          let file = paths.label(unit.name)
          let table = unit.symbols
          for index in range(unit.first_global, object.symbol_count(table)) {
            let name = table.names[index]
            let is_traced = name in wanted
            let undefined = object.symbol_undefined(table, index)
            let common = object.symbol_common(table, index)
            let bind_code = object.symbol_bind(table, index)
            if is_traced {
              if !undefined {
                lines += [f"trace-symbol: {file}: definition of {name}"]
              } else if bind_code == abi.STB_WEAK {
                lines += [f"trace-symbol: {file}: weak reference to {name}"]
              } else {
                lines += [f"trace-symbol: {file}: reference to {name}"]
              }
            }
            if !undefined and !common { continue }
            let key = symnames.symbol_key_at(table, index)
            let target = target_of(key, sites, definitions, count)
            if target == null { continue }
            let target_node = target ?? -1
            let dso_target = target_node >= count
            let pulls = if undefined { bind_code != abi.STB_WEAK or dso_target } else { common }
            if !pulls or target_node >= total or target_node == at or reachable[target_node] { continue }
            reachable[target_node] = true
            found += [target_node]
            if is_traced {
              lines += [f"trace-symbol: {file} keeps {node_label(objects, libraries, target_node)} for {name}"]
            }
          }
        }
      } else {
        let input = libraries[at - count]
        let file = paths.label(input.path)
        for symbol in input.library.symbols {
          let is_traced = traced_shared(symbol.name, symbol.version, wanted)
          if is_traced {
            if !symbol.undefined {
              lines += [f"trace-symbol: {file}: definition of {symbol.name}"]
            } else if symbol.bind == abi.STB_WEAK {
              lines += [f"trace-symbol: {file}: weak reference to {symbol.name}"]
            } else {
              lines += [f"trace-symbol: {file}: reference to {symbol.name}"]
            }
          }
          if !symbol.undefined or symbol.bind == abi.STB_WEAK { continue }
          let target = target_of(shared_key(symbol), sites, definitions, count)
          if target == null { continue }
          let target_node = target ?? -1
          if target_node >= total or target_node == at or reachable[target_node] { continue }
          reachable[target_node] = true
          found += [target_node]
          if is_traced {
            lines += [f"trace-symbol: {file} keeps {node_label(objects, libraries, target_node)} for {symbol.name}"]
          }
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
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if !object.symbol_undefined(table, index) { continue }
      let name = table.names[index]
      if name in resolution.sites or name in resolution.imports or name in reported or name not in wanted { continue }
      reported[name] = true
      if object.symbol_bind(table, index) == abi.STB_WEAK {
        lines += [f"trace-symbol: {file}: unresolved weak symbol {name}"]
      } else {
        lines += [f"trace-symbol: {file}: unresolved symbol {name}"]
      }
    }
  }
  lines
}
