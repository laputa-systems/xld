use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.version.names

pure sym(name: Str) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
}

test base_suffix_and_key_split_at_the_first_at {
  assert names.base("foo") == "foo"
  assert names.base("foo@V1") == "foo"
  assert names.base("foo@@V2") == "foo"
  assert names.base("foo@") == "foo"
  assert names.suffix("foo") == ""
  assert names.suffix("foo@V1") == "@V1"
  assert names.suffix("foo@@V2") == "@@V2"
  assert names.suffix("foo@") == "@"
  assert names.key("foo") == "foo"
  assert names.key("foo@V1") == "foo@V1"
  assert names.key("foo@@V2") == "foo"
  assert names.key("foo@") == "foo@"
}

test normalize_moves_a_default_version_suffix_into_the_field_and_keeps_other_names {
  let unit = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [], 
    symbols: object.columns_of_symbols([sym("foo"), sym("foo@V1"), sym("foo@@V2"), sym("bar@@")]), 
    first_global: 0,  relocations: [], 
  )
  let done = names.normalize(unit)
  assert [object.symbol_name(done.symbols, index) for index in range(object.symbol_count(done.symbols))] == ["foo", "foo@V1", "foo", "bar"]
  assert [object.symbol_suffix(done.symbols, index) for index in range(object.symbol_count(done.symbols))] == ["", "", "@@V2", "@@"]
  assert names.raw_at(done.symbols, 2) == "foo@@V2"
  assert names.symbol_key_at(done.symbols, 2) == "foo"
  assert names.symbol_base_at(done.symbols, 2) == "foo"
}

test local_symbols_keep_their_names {
  let unit = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [], 
    symbols: object.columns_of_symbols([sym("local@@V1"), sym("global@@V2")]), 
    first_global: 1,  relocations: [], 
  )
  let done = names.normalize(unit)
  assert object.symbol_name(done.symbols, 0) == "local@@V1"
  assert object.symbol_name(done.symbols, 1) == "global"
  assert object.symbol_suffix(done.symbols, 1) == "@@V2"
}
