##! Reduced kernel for the columnar symbol and relocation tables: builds record and column tables of
##! synthetic entries shaped like the runtime fixture closure and prints the measured segment time.
##! Usage: xsh perf-columnar.xsh -- <mode> <count>
##! Modes: symbols-build-records, symbols-build-columns, symbols-sum-records, symbols-sum-columns,
##! symbols-random-records, symbols-random-columns, symbols-materialize-columns,
##! relocations-build-records, relocations-build-columns, relocations-sum-records,
##! relocations-sum-columns, relocations-random-records, relocations-random-columns,
##! relocations-materialize-object.

use src.contracts.object

proc argument(index: Int, fallback: Str) -> Str {
  if args.len() > index { args[index] } else { fallback }
}

pure synthetic_name(index: Int) -> Str {
  f"_RNvNtCs{index}_sym{index % 1000}"
}

pure synthetic_place(index: Int) -> object.Place {
  let section = index % 17
  if index % 11 == 0 { return object.InObject(index % 5, section) }
  if index % 37 == 0 { return object.Undefined }
  if index % 101 == 0 { return object.ChunkStart(f".text.{index % 7}") }
  object.InSection(section)
}

proc build_symbol_records(n: Int) -> List[object.Symbol] {
  var entries: List[object.Symbol] = []
  for index in range(n) {
    entries += [object.Symbol(
      name: synthetic_name(index),
      value: index * 8,
      size: index % 64,
      bind: if index % 20 == 0 { 1 } else { 0 },
      kind: if index % 20 == 0 { 2 } else { 0 },
      visibility: 0,
      place: synthetic_place(index),
      suffix: if index % 97 == 0 { f"@@V{index % 3}" } else { "" },
      variant_pcs: index % 211 == 0,
      discarded_from: if index % 449 == 0 { index % 5 } else { null },
    )]
  }
  entries
}

proc build_symbol_columns(n: Int) -> object.SymbolColumns {
  var names: List[Str] = []
  var values: List[Int] = []
  var sizes: List[Int] = []
  var flags: List[Int] = []
  var sections: List[Int] = []
  var subsections: List[Int] = []
  var labels: List[Str] = []
  var suffixes: List[Str] = []
  var discarded: List[Int] = []
  for index in range(n) {
    let name = synthetic_name(index)
    let section = index % 17
    var tag = 3
    var first = section
    var second = -1
    var label = ""
    if index % 11 == 0 {
      tag = 4
      first = index % 5
      second = section
    } else if index % 37 == 0 {
      tag = 0
      first = -1
    } else if index % 101 == 0 {
      tag = 5
      first = -1
      label = f".text.{index % 7}"
    }
    let bind = if index % 20 == 0 { 1 } else { 0 }
    let kind = if index % 20 == 0 { 2 } else { 0 }
    let variant = if index % 211 == 0 { 1 } else { 0 }
    names += [name]
    values += [index * 8]
    sizes += [index % 64]
    flags += [bind + kind * 16 + variant * 1024 + tag * 2048]
    sections += [first]
    subsections += [second]
    labels += [label]
    suffixes += [if index % 97 == 0 { f"@@V{index % 3}" } else { "" }]
    discarded += [if index % 449 == 0 { index % 5 } else { -1 }]
  }
  object.SymbolColumns(
    names: names,
    values: values,
    sizes: sizes,
    flags: flags,
    sections: sections,
    subsections: subsections,
    labels: labels,
    suffixes: suffixes,
    discarded: discarded,
  )
}

proc sum_symbol_records(entries: List[object.Symbol]) -> Int {
  var total = 0
  for entry in entries {
    total += entry.value + entry.size + entry.bind + entry.kind + entry.name.byte_len()
  }
  total
}

proc sum_symbol_columns(table: object.SymbolColumns) -> Int {
  var total = 0
  let count = object.symbol_count(table)
  for index in range(count) {
    total += table.values[index] + table.sizes[index] + object.symbol_bind(table, index) + object.symbol_kind(table, index) + table.names[index].byte_len()
  }
  total
}

proc sum_symbol_columns_direct(table: object.SymbolColumns) -> Int {
  var total = 0
  let count = object.symbol_count(table)
  for index in range(count) {
    let flags = table.flags[index]
    total += table.values[index] + table.sizes[index] + flags % 16 + (flags / 16) % 16 + table.names[index].byte_len()
  }
  total
}

proc materialize_symbols(table: object.SymbolColumns) -> Int {
  var total = 0
  let count = object.symbol_count(table)
  for index in range(count) {
    let entry = object.symbol_at(table, index)
    total += entry.value + entry.size + entry.name.byte_len()
  }
  total
}

proc random_symbol_records(entries: List[object.Symbol]) -> Int {
  var total = 0
  var state = 12345
  let count = entries.len()
  for _ in range(262144) {
    state = (state * 1103515245 + 12345) % 2147483648
    let entry = entries[state % count]
    total += entry.value
  }
  total
}

proc random_symbol_columns(table: object.SymbolColumns) -> Int {
  var total = 0
  var state = 12345
  let count = object.symbol_count(table)
  for _ in range(262144) {
    state = (state * 1103515245 + 12345) % 2147483648
    total += table.values[state % count]
  }
  total
}

proc build_relocation_records(n: Int) -> List[object.Relocation] {
  var entries: List[object.Relocation] = []
  for index in range(n) {
    entries += [object.Relocation(
      offset: index * 8,
      kind: index % 16,
      symbol: index % 4096,
      addend: index % 128 - 64,
      source: if index % 200 == 0 {
        object.SourceRelocation(offset: index * 8, kind: 4, symbol: index % 4096, addend: 0)
      } else {
        null
      },
    )]
  }
  entries
}

proc build_relocation_columns(n: Int) -> object.RelocationColumns {
  var offsets: List[Int] = []
  var kinds: List[Int] = []
  var symbols: List[Int] = []
  var addends: List[Int] = []
  var sources: List[Int] = []
  var source_offsets: List[Int] = []
  var source_kinds: List[Int] = []
  var source_symbols: List[Int] = []
  var source_addends: List[Int] = []
  for index in range(n) {
    offsets += [index * 8]
    kinds += [index % 16]
    symbols += [index % 4096]
    addends += [index % 128 - 64]
    if index % 200 == 0 {
      sources += [source_offsets.len()]
      source_offsets += [index * 8]
      source_kinds += [4]
      source_symbols += [index % 4096]
      source_addends += [0]
    } else {
      sources += [-1]
    }
  }
  object.RelocationColumns(
    offsets: offsets,
    kinds: kinds,
    symbols: symbols,
    addends: addends,
    sources: sources,
    source_offsets: source_offsets,
    source_kinds: source_kinds,
    source_symbols: source_symbols,
    source_addends: source_addends,
  )
}

proc sum_relocation_records(entries: List[object.Relocation]) -> Int {
  var total = 0
  for entry in entries {
    total += entry.offset + entry.kind + entry.symbol + entry.addend
  }
  total
}

proc sum_relocation_columns(table: object.RelocationColumns) -> Int {
  var total = 0
  let count = object.relocation_count(table)
  for index in range(count) {
    total += table.offsets[index] + table.kinds[index] + table.symbols[index] + table.addends[index]
  }
  total
}

proc sum_relocation_columns_direct(table: object.RelocationColumns) -> Int {
  var total = 0
  let count = object.relocation_count(table)
  for index in range(count) {
    total += table.offsets[index] + table.kinds[index] + table.symbols[index] + table.addends[index]
  }
  total
}

proc materialize_relocations(table: object.RelocationColumns) -> Int {
  var total = 0
  let count = object.relocation_count(table)
  for index in range(count) {
    let entry = object.relocation_at(table, index)
    total += entry.offset + entry.kind + entry.symbol + entry.addend
  }
  total
}

proc random_relocation_records(entries: List[object.Relocation]) -> Int {
  var total = 0
  var state = 12345
  let count = entries.len()
  for _ in range(262144) {
    state = (state * 1103515245 + 12345) % 2147483648
    total += entries[state % count].offset
  }
  total
}

proc random_relocation_columns(table: object.RelocationColumns) -> Int {
  var total = 0
  var state = 12345
  let count = object.relocation_count(table)
  for _ in range(262144) {
    state = (state * 1103515245 + 12345) % 2147483648
    total += table.offsets[state % count]
  }
  total
}

proc now() -> Int {
  time.monotonic() ?? 0
}

proc main() {
  let mode = argument(0, "symbols-sum-records")
  let count = argument(1, "78053") as Int
  let start = now()
  var total = 0
  if mode == "symbols-build-records" {
    let entries = build_symbol_records(count)
    total = entries.len()
  } else if mode == "symbols-build-columns" {
    let table = build_symbol_columns(count)
    total = object.symbol_count(table)
  } else if mode == "symbols-sum-records" {
    let entries = build_symbol_records(count)
    let mark = now()
    total = sum_symbol_records(entries)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "symbols-sum-columns" {
    let table = build_symbol_columns(count)
    let mark = now()
    total = sum_symbol_columns(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "symbols-sum-columns-direct" {
    let table = build_symbol_columns(count)
    let mark = now()
    total = sum_symbol_columns_direct(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "symbols-random-records" {
    let entries = build_symbol_records(count)
    let mark = now()
    total = random_symbol_records(entries)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "symbols-random-columns" {
    let table = build_symbol_columns(count)
    let mark = now()
    total = random_symbol_columns(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "symbols-materialize-columns" {
    let table = build_symbol_columns(count)
    let mark = now()
    total = materialize_symbols(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-build-records" {
    let entries = build_relocation_records(count)
    total = entries.len()
  } else if mode == "relocations-build-columns" {
    let table = build_relocation_columns(count)
    total = object.relocation_count(table)
  } else if mode == "relocations-sum-records" {
    let entries = build_relocation_records(count)
    let mark = now()
    total = sum_relocation_records(entries)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-sum-columns" {
    let table = build_relocation_columns(count)
    let mark = now()
    total = sum_relocation_columns(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-sum-columns-direct" {
    let table = build_relocation_columns(count)
    let mark = now()
    total = sum_relocation_columns_direct(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-random-records" {
    let entries = build_relocation_records(count)
    let mark = now()
    total = random_relocation_records(entries)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-random-columns" {
    let table = build_relocation_columns(count)
    let mark = now()
    total = random_relocation_columns(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else if mode == "relocations-materialize-columns" {
    let table = build_relocation_columns(count)
    let mark = now()
    total = materialize_relocations(table)
    print f"MARK\t{mark - start}\t{now() - mark}"
    return
  } else {
    fail f"unknown mode: {mode}"
  }
  print f"MARK\t0\t{now() - start}\t{total}"
}

main()
