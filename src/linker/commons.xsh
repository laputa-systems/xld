##! Storage for common symbols that no input defines.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan

pure larger(left: Int, right: Int) -> Int { if left > right { left } else { right } }

pure thread_local(table: object.SymbolColumns, index: Int) -> Bool {
  object.symbol_kind(table, index) == abi.STT_TLS
}

pure largest(objects: List[object.Object], sites: Map[plan.Site], wanted_tls: Bool) -> Map[object.Symbol] {
  var commons: Map[object.Symbol] = {}
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let name = table.names[index]
      if !object.symbol_common(table, index) or name in sites { continue }
      if thread_local(table, index) != wanted_tls { continue }
      match commons.get(name) {
        Ok(known) => { commons[name] = {...known, size: larger(table.sizes[index], known.size), value: larger(table.values[index], known.value)} }
        Err(_) => { commons[name] = object.symbol_at(table, index) }
      }
    }
  }
  commons
}

type Built = {sections: List[object.Section], symbols: List[object.Symbol], relocations: List[List[object.Relocation]]}

pure storage(commons: Map[object.Symbol], name: Str, flags: Int, first: Int) -> Built {
  var symbols: List[object.Symbol] = []
  var size = 0
  var widest = 1
  for {value: common} in commons {
    let align = larger(common.value, 1)
    let offset = (size + align - 1) / align * align
    symbols += [{...common, value: offset, bind: abi.STB_GLOBAL, place: object.InSection(first)}]
    size = offset + common.size
    widest = larger(widest, align)
  }
  if symbols.is_empty() { return Built(sections: [], symbols: [], relocations: []) }
  let section = object.Section(name: name, kind: abi.SHT_NOBITS, flags: flags, align: widest, entry_size: 0, size: size, link: 0, info: 0, data: b"")
  Built(sections: [section], symbols: symbols, relocations: [[]])
}

## One .common section holding every common symbol at its largest size and alignment, and one .tls_common for
## thread-local commons.
export pure part(objects: List[object.Object], sites: Map[plan.Site]) -> linker.Part {
  let plain = storage(largest(objects, sites, false), ".common", abi.SHF_ALLOC + abi.SHF_WRITE, 0)
  let tls = storage(largest(objects, sites, true), ".tls_common", abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, plain.sections.len())
  linker.Part(
    sections: plain.sections + tls.sections,
    symbols: plain.symbols + tls.symbols,
    relocations: plain.relocations + tls.relocations,
  )
}
