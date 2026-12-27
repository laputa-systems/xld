##! PROVIDE and PROVIDE_HIDDEN commands of linker scripts: a symbol is defined only when something refers to it and no
##! input defines it, and its value expression is evaluated once the layout is known.
##! Donor: mold elf/passes.rs `add_provided_symbols` and `evaluate_provides`, elf/linker_script.rs `Expr::evaluate`.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.io.scripts
use src.script.expr

const STV_HIDDEN = 2
const STV_DEFAULT = 0

# Every name an input object defines, and every name the command line defines with `--defsym`.
pure defined_names(objects: List[object.Object], wanted: request.Request) -> Map[Bool] {
  var found: Map[Bool] = {}
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if !object.symbol_undefined(table, index) { found[table.names[index]] = true }
    }
  }
  for item in wanted.defsyms { found[item.name] = true }
  found
}

# The names an input refers to, plus the command line's roots: `-u`, `--require-defined` and `--defsym` alias targets.
pure referenced_names(objects: List[object.Object], wanted: request.Request) -> Map[Bool] {
  var found: Map[Bool] = {}
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if object.symbol_undefined(table, index) { found[table.names[index]] = true }
    }
  }
  for name in wanted.undefined { found[name] = true }
  for name in wanted.require_defined { found[name] = true }
  for item in wanted.defsyms {
    match item.value {
      request.DefsymSymbol(name) => found[name] = true
      request.DefsymAddress(_) => ()
    }
  }
  found
}

## The PROVIDE commands that take effect: the first one for each name that something refers to and no input object or
## `--defsym` defines. Later commands with the same name do not.
export pure choose(provides: List[scripts.Provision], objects: List[object.Object], wanted: request.Request) -> List[scripts.Provision] {
  if provides.is_empty() { return [] }
  let defined = defined_names(objects, wanted)
  let referenced = referenced_names(objects, wanted)
  var chosen: List[scripts.Provision] = []
  var taken: Map[Bool] = {}
  for item in provides {
    if item.name in defined or item.name in taken or item.name not in referenced { continue }
    taken[item.name] = true
    chosen += [item]
  }
  chosen
}

## The linker symbols for the chosen commands. Their places are placeholders until `apply` evaluates them.
export pure part(provides: List[scripts.Provision]) -> linker.Part {
  var symbols: List[object.Symbol] = []
  for item in provides {
    symbols += [object.Symbol(
      name: item.name,
      value: 0,
      size: 0,
      bind: abi.STB_GLOBAL,
      kind: 0,
      visibility: if item.hidden { STV_HIDDEN } else { STV_DEFAULT },
      place: object.Absolute,
    )]
  }
  linker.Part(sections: [], symbols: symbols, relocations: [])
}

type Value = {section: Int?, address: Int}

pure find_chunk(layout: plan.Layout, name: Str) -> Int {
  for index, chunk in layout.chunks {
    if chunk.name == name { return index }
  }
  -1
}

pure evaluate(item: expr.Expr, layout: plan.Layout) -> Result[Value, Str] {
  match item {
    expr.Num(value) => Ok(Value(section: null, address: value))
    expr.Sizeof(name) => {
      let at = find_chunk(layout, name)
      let size = if at < 0 { 0 } else { layout.chunks[at].size }
      Ok(Value(section: null, address: size))
    }
    expr.Addr(name) => {
      let at = find_chunk(layout, name)
      if at < 0 { return Err(f"linker script: ADDR() referenced non-existent section: {name}") }
      Ok(Value(section: at, address: layout.chunks[at].address))
    }
    expr.Add(left, right) => {
      let first = evaluate(left, layout)?
      let second = evaluate(right, layout)?
      if first.section != null and second.section != null {
        let left_name = layout.chunks[first.section ?? 0].name
        let right_name = layout.chunks[second.section ?? 0].name
        return Err(f"linker script: invalid addition of two section-relative values: {left_name} and {right_name}")
      }
      let section = if first.section != null { first.section } else { second.section }
      Ok(Value(section: section, address: first.address + second.address))
    }
    expr.Sub(left, right) => {
      let first = evaluate(left, layout)?
      let second = evaluate(right, layout)?
      if first.section == null and second.section != null {
        let name = layout.chunks[second.section ?? 0].name
        return Err(f"linker script: invalid subtraction of section-relative value: {name}")
      }
      let section = if second.section != null { null } else { first.section }
      Ok(Value(section: section, address: first.address - second.address))
    }
  }
}

pure symbol_index(unit: object.Object, item: scripts.Provision) -> Int {
  let table = unit.symbols
  for index in range(unit.first_global, object.symbol_count(table)) {
    if table.names[index] == item.name and object.symbol_bind(table, index) == abi.STB_GLOBAL and object.symbol_absolute(table, index) {
      let visibility = object.symbol_visibility(table, index)
      if visibility == (if item.hidden { STV_HIDDEN } else { STV_DEFAULT }) { return index }
    }
  }
  -1
}

## The objects with the value of each chosen PROVIDE symbol filled in from the finished layout.
export type Applied = {objects: List[object.Object], warnings: List[Str]}

## Evaluates every chosen command against the finished layout and fills in its symbol. An expression that cannot be
## evaluated is a report, or a warning under `--noinhibit-exec`.
export pure apply(objects: List[object.Object], owner: Int, layout: plan.Layout, provides: List[scripts.Provision], noinhibit: Bool) -> Result[Applied, failure.LinkError] {
  if provides.is_empty() { return Ok(Applied(objects: objects, warnings: [])) }
  let unit = objects[owner]
  let table = unit.symbols
  var edits: List[object.SymbolEdit] = []
  var errors: List[Str] = []
  var warnings: List[Str] = []
  for item in provides {
    let index = symbol_index(unit, item)
    if index < 0 { continue }
    match evaluate(item.value, layout) {
      Ok(value) => {
        let symbol = object.symbol_at(table, index)
        if let section_index = value.section {
          let chunk = layout.chunks[section_index]
          if chunk.pieces.is_empty() {
            edits += [object.SymbolEdit(index: index, entry: {...symbol, value: value.address, place: object.Absolute})]
          } else {
            let piece = chunk.pieces[0]
            let base = chunk.address + piece.offset
            edits += [object.SymbolEdit(index: index, entry: {...symbol, value: value.address - base, place: object.InObject(piece.object, piece.section)})]
          }
        } else {
          edits += [object.SymbolEdit(index: index, entry: {...symbol, value: value.address, place: object.Absolute})]
        }
      }
      Err(message) => {
        if noinhibit { warnings += [message] } else { errors += [message] }
      }
    }
  }
  if !errors.is_empty() { return Err(failure.LinkError.Report(lines: errors)) }
  if edits.is_empty() { return Ok(Applied(objects: objects, warnings: warnings)) }
  var copied = objects
  copied[owner] = {...unit, symbols: object.update_symbols(table, edits)}
  Ok(Applied(objects: copied, warnings: warnings))
}
