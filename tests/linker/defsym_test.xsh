use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.linker.defsym
use src.resolve.symbols

pure symbol(name: Str, bind: Int, kind: Int, value: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 4, bind: bind, kind: kind, visibility: 0, place: place)
}

# Sections: 0 null, 1 .text. Globals: real (function in .text at 16), data (absolute 7), shared (common), later (weak, undefined).
pure unit(name: Str, symbols: List[object.Symbol]) -> object.Object {
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: 0, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, entry_size: 0, size: 4, link: 0, info: 0, data: b"abcd"),
    ], 
    symbols: object.columns_of_symbols([symbol("", 0, 0, 0, object.Undefined)] + symbols), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
}

pure inputs() -> List[object.Object] {
  [unit("a.o", [
    symbol("real", abi.STB_GLOBAL, 2, 16, object.InSection(1)),
    symbol("data", abi.STB_GLOBAL, 1, 7, object.Absolute),
    symbol("shared", abi.STB_GLOBAL, 1, 8, object.Common),
    symbol("fixed", abi.STB_WEAK, 1, 0, object.InSection(1)),
  ])]
}

pure number(name: Str, value: Int) -> request.Defsym { request.Defsym(name: name, value: request.DefsymAddress(value)) }

pure alias(name: Str, target: Str) -> request.Defsym { request.Defsym(name: name, value: request.DefsymSymbol(target)) }

pure edge(name: Str) -> object.Symbol { symbol(name, abi.STB_GLOBAL, 0, 0, object.ImageEnd) }

# The symbols the part defines, or the message of the failure.
pure defined(defsyms: List[request.Defsym], edges: List[object.Symbol]) -> Result[List[object.Symbol], failure.LinkError] {
  let objects = defsym.override(inputs(), defsym.names(request.Request(inputs: [], limits: request.Limits(), defsyms: defsyms)))
  let found = symbols.resolve(objects)?
  Ok(defsym.part(objects, found.sites, edges, defsyms)?.symbols)
}

pure message(outcome: Result[List[object.Symbol], failure.LinkError]) -> Str {
  match outcome {
    Ok(_) => "ok"
    Err(problem) => problem.message
  }
}

test a_number_is_an_absolute_global_symbol {
  let found = defined([number("fixed", 8), number("neg", -2)], [])?
  assert found[0] == object.Symbol(name: "fixed", value: 8, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Absolute)
  assert found[1].value == -2
}

test an_alias_has_the_place_value_and_type_of_its_target {
  let found = defined([alias("renamed", "real")], [])?
  assert found == [object.Symbol(name: "renamed", value: 16, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InObject(0, 1))]
}

test an_alias_of_an_absolute_symbol_stays_absolute {
  let found = defined([alias("copy", "data")], [])?
  assert found[0].place == object.Absolute
  assert found[0].value == 7
}

test an_alias_may_name_a_definition_that_follows_it {
  let found = defined([alias("first", "second"), alias("second", "real")], [])?
  assert [item.name for item in found] == ["first", "second"]
  assert found[0].place == object.InObject(0, 1)
  assert found[0].value == 16
}

test the_last_definition_of_a_name_wins {
  let found = defined([number("x", 1), number("x", 2)], [])?
  assert [item.value for item in found] == [2]
}

test an_alias_of_a_symbol_the_linker_defines_copies_its_place {
  let found = defined([alias("top", "_end")], [edge("_end")])?
  assert found[0].place == object.ImageEnd
}

test an_alias_of_nothing_is_an_undefined_symbol {
  assert message(defined([alias("x", "missing")], [])) == "--defsym: undefined symbol: missing"
  assert message(defined([alias("x", "y"), alias("y", "x")], [])) == "--defsym: undefined symbol: y"
}

test an_alias_of_a_name_the_defsym_replaced_is_not_undefined_when_the_replacement_defines_it {
  let found = defined([number("real", 3), alias("copy", "real")], [])?
  assert found[1].place == object.Absolute
  assert found[1].value == 3
}

test an_alias_of_a_common_symbol_is_refused_by_name {
  assert message(defined([alias("x", "shared")], [])) == "unsupported: --defsym: alias of the common symbol shared"
}

test an_input_definition_of_a_defsym_name_becomes_a_reference {
  let objects = defsym.override(inputs(), ["real", "shared", "absent"])
  assert object.symbol_place(objects[0].symbols, 1) == object.Undefined
  assert object.symbol_place(objects[0].symbols, 3) == object.Undefined
  assert object.symbol_at(objects[0].symbols, 2) == object.symbol_at(inputs()[0].symbols, 2)
  assert symbols.resolve(objects)?.sites.keys() == ["data", "fixed"]
}

test a_symbol_the_linker_defines_under_the_same_name_is_dropped {
  let edges = linker_part([edge("_end"), edge("_etext")])
  let kept = defsym.unshadowed(edges, linker_part([symbol("_end", abi.STB_GLOBAL, 0, 5, object.Absolute)]))
  assert [item.name for item in kept.symbols] == ["_etext"]
}

pure linker_part(entries: List[object.Symbol]) -> linker.Part {
  linker.Part(sections: [], symbols: entries, relocations: [])
}

test the_names_to_pull_are_the_undefined_names_and_the_alias_targets {
  let wanted = request.Request(inputs: [], limits: request.Limits(), undefined: ["u"], defsyms: [alias("a", "t"), number("n", 1)])
  assert defsym.references(wanted) == ["u", "t"]
  assert defsym.names(wanted) == ["a", "n"]
}

test an_alias_of_common_storage_uses_the_storage_place {
  let objects = inputs()
  let found = symbols.resolve(objects)?
  let storage = [symbol("shared", abi.STB_GLOBAL, 1, 8, object.InObject(1, 2))]
  let part = defsym.part(objects, found.sites, [], [alias("other", "shared")], false, storage)?
  assert part.symbols[0] == object.Symbol(name: "other", value: 8, size: 0, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.InObject(1, 2))
}
