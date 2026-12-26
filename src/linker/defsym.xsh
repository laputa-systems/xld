##! `--defsym=NAME=VALUE`: definitions from the command line. They beat definitions from the inputs.
##! Donor: mold elf/passes.rs `prepare_defsyms` and `evaluate_defsyms`.
##!
##! A number defines an absolute symbol. A name defines an alias of an input's or the linker's symbol: the same place
##! and value, type and visibility, and size 0. An alias may name another `--defsym` name, in any order.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request

# The last `--defsym` of each name wins, as when the donor evaluates them in order.
pure effective(defsyms: List[request.Defsym]) -> List[request.Defsym] {
  var last: Map[Int] = {}
  for index, item in defsyms { last[item.name] = index }
  var kept: List[request.Defsym] = []
  for index, item in defsyms {
    if (last.get(item.name) ?? -1) == index { kept += [item] }
  }
  kept
}

## The names the command line defines.
export pure names(wanted: request.Request) -> List[Str] {
  [item.name for item in wanted.defsyms]
}

# The name an alias refers to, or null for a number.
pure target_of(item: request.Defsym) -> Str? {
  match item.value {
    request.DefsymSymbol(name) => name
    request.DefsymAddress(_) => null
  }
}

## The names the command line refers to without defining them: `-u` names and the targets of aliases. They take part in
## archive selection and are roots of section garbage collection.
export pure references(wanted: request.Request) -> List[Str] {
  var found = wanted.undefined
  for item in wanted.defsyms {
    if let target = target_of(item) { found += [target] }
  }
  found
}

pure undefined_symbol(name: Str) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
}

## A stand-in input that refers to the target of every alias, so that the linker defines the boundary symbols they name.
export pure target_references(defsyms: List[request.Defsym], machine: request.Machine) -> object.Object {
  let targets = [target for item in defsyms for target in [target_of(item)] if target != null]
  object.Object(name: "<defsym>", machine: machine, sections: [], symbols: [undefined_symbol(target ?? "") for target in targets], first_global: 0, relocations: [])
}

## Makes every definition of a defsym name in the inputs a reference to it, so that it is not a duplicate and keeps no
## section alive.
export pure override(objects: List[object.Object], defined: List[Str]) -> List[object.Object] {
  if defined.is_empty() { return objects }
  var taken: Map[Bool] = {}
  for name in defined { taken[name] = true }
  var result: List[object.Object] = []
  for unit in objects {
    var symbols = unit.symbols
    for index in range(unit.first_global, symbols.len()) {
      let symbol = symbols[index]
      if symbol.name in taken and !(symbol.place is object.Undefined) {
        symbols[index] = {...symbol, value: 0, size: 0, bind: abi.STB_GLOBAL, place: object.Undefined}
      }
    }
    result += [{...unit, symbols: symbols}]
  }
  result
}

# The symbol an alias copies, with the place spelled so that it means the same in the linker's object. Null for a name
# that nothing defines yet.
pure target_symbol(target: Str, objects: List[object.Object], sites: Map[plan.Site], edges: Map[object.Symbol], done: Map[object.Symbol], storage: Map[object.Symbol]) -> Result[object.Symbol?, failure.LinkError] {
  if let Ok(known) = done.get(target) { return Ok(known) }
  if let Ok(known) = storage.get(target) { return Ok(known) }
  if let Ok(site) = sites.get(target) {
    let symbol = objects[site.object].symbols[site.symbol]
    match symbol.place {
      object.InSection(section) => { return Ok({...symbol, place: object.InObject(site.object, section)}) }
      else => { return Ok(symbol) }
    }
  }
  if let Ok(symbol) = edges.get(target) {
    if symbol.place is object.InSection(_) { return Err(failure.unsupported(f"--defsym: alias of {target}, which the linker places in a section of its own")) }
    return Ok(symbol)
  }
  Ok(null)
}

pure is_common(objects: List[object.Object], name: Str) -> Bool {
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if symbol.name == name and symbol.place is object.Common { return true }
    }
  }
  false
}

pure made(item: request.Defsym, from: object.Symbol?) -> object.Symbol? {
  match item.value {
    request.DefsymAddress(value) => object.Symbol(name: item.name, value: value, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Absolute)
    request.DefsymSymbol(_) => {
      if from == null { return null }
      let symbol = from ?? undefined_symbol("")
      object.Symbol(name: item.name, value: symbol.value, size: 0, bind: abi.STB_GLOBAL, kind: symbol.kind, visibility: symbol.visibility, place: symbol.place)
    }
  }
}

## The symbols that `--defsym` defines. `edges` are the symbols the linker defines at the image's edges. An alias of
## a name that nothing defines is `--defsym: undefined symbol: NAME`.
export pure part(objects: List[object.Object], sites: Map[plan.Site], edges: List[object.Symbol], defsyms: List[request.Defsym], relocatable: Bool = false, storage: List[object.Symbol] = []) -> Result[linker.Part, failure.LinkError] {
  var known: Map[object.Symbol] = {}
  for symbol in edges { known[symbol.name] = symbol }
  var common_storage: Map[object.Symbol] = {}
  for symbol in storage { common_storage[symbol.name] = symbol }
  var done: Map[object.Symbol] = {}
  var waiting = effective(defsyms)
  for _ in range(waiting.len() + 1) {
    var stuck: List[request.Defsym] = []
    for item in waiting {
      var from: object.Symbol? = null
      if let target = target_of(item) { from = target_symbol(target, objects, sites, known, done, common_storage)? }
      let symbol = made(item, from)
      if symbol == null { stuck += [item] } else { done[item.name] = symbol ?? undefined_symbol("") }
    }
    waiting = stuck
  }
  if !waiting.is_empty() {
    let target = target_of(waiting[0]) ?? waiting[0].name
    if is_common(objects, target) {
      if relocatable { return Err(failure.unsupported(f"--defsym: cannot alias common symbol {target} with -r")) }
      return Err(failure.unsupported(f"--defsym: alias of the common symbol {target}"))
    }
    return Err(failure.LinkError.Undefined(symbol: target, input: "", message: f"--defsym: undefined symbol: {target}"))
  }
  let ordered = [done[item.name] ?? undefined_symbol("") for item in effective(defsyms)]
  Ok(linker.Part(sections: [], symbols: ordered, relocations: []))
}

## The symbols of `edges` that no `--defsym` redefines.
export pure unshadowed(edges: linker.Part, aliases: linker.Part) -> linker.Part {
  var taken: Map[Bool] = {}
  for symbol in aliases.symbols { taken[symbol.name] = true }
  {...edges, symbols: [symbol for symbol in edges.symbols if symbol.name not in taken]}
}
