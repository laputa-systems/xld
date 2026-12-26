##! Fixture probe for the columnar tables: parses every object in a directory and keeps the tables
##! either as contract records or as columnar storage, printing build and read marks.
##! Usage: xsh perf-columnar-fixture.xsh -- <objects-dir> <records|columns>

use src.contracts.object
use src.contracts.request
use src.elf.columns
use src.elf.object as reader
use src.elf.columns_reader

proc argument(index: Int, fallback: Str) -> Str {
  if args.len() > index { args[index] } else { fallback }
}

proc now() -> Int { time.monotonic() ?? 0 }

proc record_checksum(unit: object.Object) -> Int {
  var total = 0
  for symbol in unit.symbols {
    total += symbol.value + symbol.size + symbol.bind + symbol.kind + symbol.name.byte_len()
  }
  for group in unit.relocations {
    for entry in group {
      total += entry.offset + entry.kind + entry.symbol + entry.addend
    }
  }
  total + unit.sections.len() + unit.first_global
}

proc column_checksum(symbols: columns.Symbols, relocations: List[columns.Relocations], sections: Int, first_global: Int) -> Int {
  var total = sections + first_global
  for index in range(columns.symbol_count(symbols)) {
    let flags = symbols.flags[index]
    total += symbols.values[index] + symbols.sizes[index] + flags % 16 + (flags / 16) % 16 + symbols.names[index].byte_len()
  }
  for group in relocations {
    let count = columns.relocation_count(group)
    for index in range(count) {
      total += group.offsets[index] + group.kinds[index] + group.symbols[index] + group.addends[index]
    }
  }
  total
}

proc main() {
  let root = Path.parse_bytes(bytes.from_text(argument(0, "."))) ?? p"."
  let mode = argument(1, "records")
  let limits = request.Limits()
  let entries = fs.children(root)? |> sort-by .name
  let start = now()
  if mode == "records" {
    var objects: List[object.Object] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      objects += [reader.parse(entry.name, data, limits)?]
    }
    let mark = now()
    var total = 0
    for unit in objects { total += record_checksum(unit) }
    print f"MARK\t{mark - start}\t{now() - mark}\t{total}\t{objects.len()}"
    return
  }
  if mode == "columns" {
    var symbols: List[columns.Symbols] = []
    var relocations: List[List[columns.Relocations]] = []
    var sections: List[Int] = []
    var first_globals: List[Int] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      let unit = reader.parse(entry.name, data, limits)?
      symbols += [columns.columns_of_symbols(unit.symbols)]
      var groups: List[columns.Relocations] = []
      for group in unit.relocations { groups += [columns.columns_of_relocations(group)] }
      relocations += [groups]
      sections += [unit.sections.len()]
      first_globals += [unit.first_global]
    }
    let mark = now()
    var total = 0
    for index in range(symbols.len()) {
      total += column_checksum(symbols[index], relocations[index], sections[index], first_globals[index])
    }
    print f"MARK\t{mark - start}\t{now() - mark}\t{total}\t{symbols.len()}"
    return
  }
  if mode == "columnar" {
    var objects: List[columns_reader.ColumnarObject] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      objects += [columns_reader.parse_columnar(entry.name, data, limits)?]
    }
    let mark = now()
    var total = 0
    for unit in objects { total += column_checksum(unit.symbols, unit.relocations, unit.sections.len(), unit.first_global) }
    print f"MARK\t{mark - start}\t{now() - mark}\t{total}\t{objects.len()}"
    return
  }
  if mode == "convert-only" {
    var symbols: List[columns.Symbols] = []
    var relocations: List[List[columns.Relocations]] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      let unit = reader.parse(entry.name, data, limits)?
      symbols += [columns.columns_of_symbols(unit.symbols)]
      var groups: List[columns.Relocations] = []
      for group in unit.relocations { groups += [columns.columns_of_relocations(group)] }
      relocations += [groups]
    }
    let mark = now()
    print f"MARK\t{mark - start}\t{now() - mark}\t{symbols.len() + relocations.len()}"
    return
  }
  fail f"unknown mode: {mode}"
}

main()
