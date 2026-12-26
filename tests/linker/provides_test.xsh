use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.io.scripts
use src.linker.provides
use src.script.expr

pure object_with_text() -> object.Object {
  object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, entry_size: 0, size: 32, link: 0, info: 0, data: b""),
    ], 
    symbols: object.columns_of_symbols([object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
}

pure linker_object(names: List[Str]) -> object.Object {
  var symbols: List[object.Symbol] = []
  for name in names {
    symbols += [object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Absolute)]
  }
  object.Object(
    name: "<linker>", 
    machine: request.Amd64, 
    sections: [object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")], 
    symbols: object.columns_of_symbols(symbols), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[]]), 
  )
}

pure layout() -> plan.Layout {
  plan.Layout(
    chunks: [plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: 6, align: 4, address: 4096, offset: 0, size: 32, pieces: [plan.Piece(object: 0, section: 1, offset: 0)])],
    segments: [],
    addresses: [[null, 4096]],
    file_size: 32,
    positions: [[null, null]],
  )
}

pure provision(name: Str, value: expr.Expr, hidden: Bool = false) -> scripts.Provision {
  scripts.Provision(name: name, value: value, hidden: hidden, script: "s.ld", line: 1)
}

pure ask() -> request.Request {
  request.Request(inputs: [], limits: request.Limits())
}

test a_provide_is_chosen_only_when_referenced_undefined_and_first {
  let referencing = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "defined", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Absolute),
      object.Symbol(name: "wanted", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined),
      object.Symbol(name: "defined", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[]]), 
  )
  let items = [
    provision("defined", expr.Num(1)),
    provision("wanted", expr.Num(2)),
    provision("wanted", expr.Num(3), true),
    provision("unused", expr.Num(4)),
    provision("wanted", expr.Num(5)),
  ]
  let chosen = provides.choose(items, [referencing], ask())
  assert [item.name for item in chosen] == ["wanted"]
  assert chosen[0].value == expr.Num(2)
  assert !chosen[0].hidden
  let linked = provides.part(chosen)
  assert linked.symbols[0].bind == abi.STB_GLOBAL
  assert linked.symbols[0].kind == 0
  assert linked.symbols[0].visibility == 0
  assert linked.symbols[0].place == object.Absolute
  let hidden = provides.part([provision("x", expr.Num(1), true)])
  assert hidden.symbols[0].visibility == 2
}

test apply_evaluates_absolute_and_section_relative_values {
  let objects = [object_with_text(), linker_object(["number", "in_text", "size"])]
  let active = [
    provision("number", expr.Add(expr.Num(64), expr.Sub(expr.Num(16), expr.Num(14)))),
    provision("in_text", expr.Add(expr.Addr(".text"), expr.Num(8))),
    provision("size", expr.Sizeof(".text")),
  ]
  let applied = provides.apply(objects, 1, layout(), active, false)?
  let symbols = applied.objects[1].symbols
  assert object.symbol_place(symbols, 0) == object.Absolute
  assert object.symbol_value(symbols, 0) == 66
  assert object.symbol_place(symbols, 1) == object.InObject(0, 1)
  assert object.symbol_value(symbols, 1) == 8
  assert object.symbol_place(symbols, 2) == object.Absolute
  assert object.symbol_value(symbols, 2) == 32
}

test apply_reports_bad_expressions_as_the_donor_words_them {
  let objects = [object_with_text(), linker_object(["a", "b", "c"])]
  let cases = [
    {value: expr.Addr(".missing"), message: "linker script: ADDR() referenced non-existent section: .missing"},
    {value: expr.Add(expr.Addr(".text"), expr.Addr(".text")), message: "linker script: invalid addition of two section-relative values: .text and .text"},
    {value: expr.Sub(expr.Num(4096), expr.Addr(".text")), message: "linker script: invalid subtraction of section-relative value: .text"},
  ]
  for item in cases {
    let outcome = provides.apply(objects, 1, layout(), [provision("a", item.value)], false)
    match outcome {
      Ok(_) => assert false, "accepted"
      Err(failure.LinkError.Report {lines: lines, ..}) => assert lines == [item.message]
      Err(other) => assert false, other.message
    }
  }
  let tolerated = provides.apply(objects, 1, layout(), [provision("a", expr.Addr(".missing"))], true)?
  assert tolerated.warnings == ["linker script: ADDR() referenced non-existent section: .missing"]
}
