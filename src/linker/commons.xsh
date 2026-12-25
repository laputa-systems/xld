##! Storage for common symbols that no input defines.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan

pure larger(left: Int, right: Int) -> Int { if left > right { left } else { right } }

pure thread_local(symbol: object.Symbol) -> Bool {
  symbol.kind == abi.STT_TLS
}

pure largest(objects: List[object.Object], sites: Map[plan.Site], wanted_tls: Bool) -> Map[object.Symbol] {
  var commons: Map[object.Symbol] = {}
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if !(symbol.place is object.Common) or symbol.name in sites { continue }
      if thread_local(symbol) != wanted_tls { continue }
      match commons.get(symbol.name) {
        Ok(known) => { commons[symbol.name] = {...known, size: larger(symbol.size, known.size), value: larger(symbol.value, known.value)} }
        Err(_) => { commons[symbol.name] = symbol }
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
    symbols += [{...common, value: offset, bind: abi.STB_GLOBAL, visibility: 0, place: object.InSection(first)}]
    size = offset + common.size
    widest = larger(widest, align)
  }
  if symbols.is_empty() { return Built(sections: [], symbols: [], relocations: []) }
  let section = object.Section(name: name, kind: abi.SHT_NOBITS, flags: flags, align: widest, entry_size: 0, size: size, link: 0, info: 0, data: b"")
  Built(sections: [section], symbols: symbols, relocations: [[]])
}

## One .bss section holding every common symbol at its largest size and alignment, and one .tls_common for
## thread-local commons.
export pure part(objects: List[object.Object], sites: Map[plan.Site]) -> linker.Part {
  let plain = storage(largest(objects, sites, false), ".bss", abi.SHF_ALLOC + abi.SHF_WRITE, 0)
  let tls = storage(largest(objects, sites, true), ".tls_common", abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, plain.sections.len())
  linker.Part(
    sections: plain.sections + tls.sections,
    symbols: plain.symbols + tls.symbols,
    relocations: plain.relocations + tls.relocations,
  )
}
