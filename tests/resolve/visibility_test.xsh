use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.resolve.symbols

const V_INTERNAL = 1
const V_HIDDEN = 2
const V_PROTECTED = 3
const V_DEFAULT = 0

pure symbol(name: Str, visibility: Int, bind: Int = abi.STB_GLOBAL) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: 0, visibility: visibility, place: object.Undefined)
}

pure unit(name: Str, symbols: List[object.Symbol], first_global: Int = 0) -> object.Object {
  object.Object(name: name,  machine: request.Amd64,  sections: [],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: [])
}

pure visibility_of(result: List[object.Object], at: Int, name: Str) -> Int? {
  let table = result[at].symbols
  for index in range(object.symbol_count(table)) {
    if table.names[index] == name { return object.symbol_visibility(table, index) }
  }
  null
}

test the_most_restrictive_visibility_wins_across_objects {
  let objects = [
    unit("a.o", [symbol("foo", V_DEFAULT), symbol("bar", V_PROTECTED)]),
    unit("b.o", [symbol("foo", V_HIDDEN), symbol("bar", V_DEFAULT)]),
    unit("c.o", [symbol("foo", V_DEFAULT), symbol("baz", V_DEFAULT)]),
  ]
  let merged = symbols.merge_visibility(objects)
  assert visibility_of(merged, 0, "foo") == V_HIDDEN
  assert visibility_of(merged, 1, "foo") == V_HIDDEN
  assert visibility_of(merged, 2, "foo") == V_HIDDEN
  assert visibility_of(merged, 0, "bar") == V_PROTECTED
  assert visibility_of(merged, 1, "bar") == V_PROTECTED
  assert visibility_of(merged, 2, "baz") == V_DEFAULT
}

test internal_counts_as_hidden_and_local_symbols_keep_their_own {
  let objects = [
    unit("a.o", [symbol(".Llocal", V_HIDDEN, bind: abi.STB_LOCAL), symbol("foo", V_INTERNAL)], 1),
    unit("b.o", [symbol("foo", V_DEFAULT)]),
  ]
  let merged = symbols.merge_visibility(objects)
  assert object.symbol_visibility(merged[0].symbols, 0) == V_HIDDEN
  assert visibility_of(merged, 0, "foo") == V_HIDDEN
  assert visibility_of(merged, 1, "foo") == V_HIDDEN
}

test a_name_seen_once_keeps_its_visibility_and_a_missing_name_returns_nothing {
  let merged = symbols.merge_visibility([unit("a.o", [symbol("only", V_PROTECTED)])])
  assert visibility_of(merged, 0, "only") == V_PROTECTED
  assert visibility_of(merged, 0, "absent") == null
}
