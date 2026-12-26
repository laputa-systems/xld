##! Fixture probe for the columnar tables: parses every object in a directory in the column
##! representation the linker uses and checksums either materialized records or the columns directly.
##! Usage: xsh perf-columnar-fixture.xsh -- <objects-dir> <records|columns|columnar|convert-only>

use src.contracts.object
use src.contracts.request
use src.elf.object as reader

proc argument(index: Int, fallback: Str) -> Str {
  if args.len() > index { args[index] } else { fallback }
}

proc now() -> Int { time.monotonic() ?? 0 }

proc record_checksum(unit: object.Object) -> Int {
  var total = 0
  for symbol in object.symbols_of(unit.symbols) {
    total += symbol.value + symbol.size + symbol.bind + symbol.kind + symbol.name.byte_len()
  }
  for group in unit.relocations {
    for entry in object.relocations_of(group) {
      total += entry.offset + entry.kind + entry.symbol + entry.addend
    }
  }
  total + unit.sections.len() + unit.first_global
}

proc column_checksum(symbols: object.SymbolColumns, relocations: List[object.RelocationColumns], sections: Int, first_global: Int) -> Int {
  var total = sections + first_global
  for index in range(object.symbol_count(symbols)) {
    let flags = symbols.flags[index]
    total += symbols.values[index] + symbols.sizes[index] + flags % 16 + (flags / 16) % 16 + symbols.names[index].byte_len()
  }
  for group in relocations {
    let count = object.relocation_count(group)
    for index in range(count) {
      total += group.offsets[index] + group.kinds[index] + group.symbols[index] + group.addends[index]
    }
  }
  total
}

proc main() {
  let root = Path.parse_bytes(bytes.from_text(argument(0, "."))) ?? p"."
  let mode = argument(1, "columns")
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
  if mode == "columns" or mode == "columnar" {
    var objects: List[object.Object] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      objects += [reader.parse(entry.name, data, limits)?]
    }
    let mark = now()
    var total = 0
    for unit in objects { total += column_checksum(unit.symbols, unit.relocations, unit.sections.len(), unit.first_global) }
    print f"MARK\t{mark - start}\t{now() - mark}\t{total}\t{objects.len()}"
    return
  }
  if mode == "convert-only" {
    var objects: List[object.Object] = []
    for entry in entries {
      if entry.kind != "file" { continue }
      let data = entry.path.read_bytes()?
      objects += [reader.parse(entry.name, data, limits)?]
    }
    let mark = now()
    print f"MARK\t{mark - start}\t{now() - mark}\t{objects.len()}"
    return
  }
  fail f"unknown mode: {mode}"
}

main()
