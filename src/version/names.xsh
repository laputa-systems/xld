##! Names with a `.symver` version suffix. The donor interns `foo@@V` under `foo`, keeps `foo@V` as its own key,
##! and reads the displayed name as the part before the first `@`. Donor: mold elf/input_files.rs
##! `register_global_symbols` and elf/symbol.rs `name_len`.

use src.contracts.object

## The part of a name before its first `@`, or the whole name.
export pure base(name: Str) -> Str {
  let at = name.find("@") ?? -1
  if at < 0 { name } else { name.byte_slice(0, at) }
}

## The suffix from the first `@`, or "" when there is none.
export pure suffix(name: Str) -> Str {
  let at = name.find("@") ?? -1
  if at < 0 { "" } else { name.byte_slice(at) }
}

## The name a reference binds by: `foo@@V` binds as `foo`; `foo@V` and a final `foo@` keep their suffix.
export pure key(name: Str) -> Str {
  let at = name.find("@") ?? -1
  if at < 0 { return name }
  if name.byte_slice(at).starts_with("@@") { name.byte_slice(0, at) } else { name }
}

## The name as written in the object, with the suffix of a `@@V` symbol restored.
export pure raw(symbol: object.Symbol) -> Str {
  if symbol.suffix == "" { symbol.name } else { symbol.name + symbol.suffix }
}

## The resolution key of a symbol.
export pure symbol_key(symbol: object.Symbol) -> Str {
  if symbol.suffix == "" and symbol.name.find("@") == null { return symbol.name }
  key(raw(symbol))
}

## The base name of a symbol.
export pure symbol_base(symbol: object.Symbol) -> Str {
  base(raw(symbol))
}

## The name as written in the object, from the columns, with the suffix of a `@@V` symbol restored.
export pure raw_at(table: object.SymbolColumns, index: Int) -> Str {
  let suffix = object.symbol_suffix(table, index)
  if suffix == "" { table.names[index] } else { table.names[index] + suffix }
}

## The resolution key of a columnar symbol.
export pure symbol_key_at(table: object.SymbolColumns, index: Int) -> Str {
  let suffix = object.symbol_suffix(table, index)
  let name = table.names[index]
  if suffix == "" and name.find("@") == null { return name }
  key(raw_at(table, index))
}

## The base name of a columnar symbol.
export pure symbol_base_at(table: object.SymbolColumns, index: Int) -> Str {
  base(raw_at(table, index))
}

# Whether the symbol's name carries a `@@V` suffix the columns have not split out yet.
pure needs_normalize(name: Str, suffix: Str) -> Bool {
  if suffix != "" { return false }
  let at = name.find("@") ?? -1
  if at < 0 { return false }
  name.byte_slice(at).starts_with("@@")
}

## An object whose global symbols carry `@@V` in the normalized form: name without the suffix, and the suffix in `suffix`.
export pure normalize(unit: object.Object) -> object.Object {
  let table = unit.symbols
  let count = object.symbol_count(table)
  var any = false
  for index in range(unit.first_global, count) {
    if needs_normalize(table.names[index], object.symbol_suffix(table, index)) { any = true }
  }
  if !any { return unit }
  var names = table.names
  var suffixes = table.suffixes ?? ["" for _ in range(count)]
  for index in range(unit.first_global, count) {
    let name = table.names[index]
    if !needs_normalize(name, object.symbol_suffix(table, index)) { continue }
    let at = name.find("@") ?? 0
    names[index] = name.byte_slice(0, at)
    suffixes[index] = name.byte_slice(at)
  }
  {...unit, symbols: {...table, names: names, suffixes: suffixes}}
}
