##! Names with a `.symver` version suffix. The donor interns `foo@@V` under `foo`, keeps `foo@V` as its own key,
##! and reads the displayed name as the part before the first `@`. Donor: mold elf/input_files.rs
##! `register_global_symbols` and elf/symbol.rs `name_len`.

use src.contracts.object

pure at_of(name: Str) -> Int {
  for index in range(name.byte_len()) {
    if (name.byte_at(index) ?? 0) == 64 { return index }
  }
  -1
}

## The part of a name before its first `@`, or the whole name.
export pure base(name: Str) -> Str {
  let at = at_of(name)
  if at < 0 { name } else { name.byte_slice(0, at) }
}

## The suffix from the first `@`, or "" when there is none.
export pure suffix(name: Str) -> Str {
  let at = at_of(name)
  if at < 0 { "" } else { name.byte_slice(at) }
}

## The name a reference binds by: `foo@@V` binds as `foo`; `foo@V` and a final `foo@` keep their suffix.
export pure key(name: Str) -> Str {
  let at = at_of(name)
  if at < 0 { return name }
  if name.byte_slice(at).starts_with("@@") { name.byte_slice(0, at) } else { name }
}

## The name as written in the object, with the suffix of a `@@V` symbol restored.
export pure raw(symbol: object.Symbol) -> Str {
  if symbol.suffix == "" { symbol.name } else { symbol.name + symbol.suffix }
}

## The resolution key of a symbol.
export pure symbol_key(symbol: object.Symbol) -> Str {
  key(raw(symbol))
}

## The base name of a symbol.
export pure symbol_base(symbol: object.Symbol) -> Str {
  base(raw(symbol))
}

# `foo@@V` becomes name `foo` and suffix `@@V`; every other name is unchanged.
pure normalize_symbol(symbol: object.Symbol) -> object.Symbol {
  if symbol.suffix != "" { return symbol }
  let at = at_of(symbol.name)
  if at < 0 { return symbol }
  let rest = symbol.name.byte_slice(at)
  if !rest.starts_with("@@") { return symbol }
  {...symbol, name: symbol.name.byte_slice(0, at), suffix: rest}
}

## An object whose global symbols carry `@@V` in the normalized form: name without the suffix, and the suffix in `suffix`.
export pure normalize(unit: object.Object) -> object.Object {
  var symbols = unit.symbols
  for index in range(unit.first_global, symbols.len()) {
    symbols[index] = normalize_symbol(symbols[index])
  }
  {...unit, symbols: symbols}
}
