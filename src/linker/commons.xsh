##! Storage for common symbols that no input defines.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.plan

pure larger(left: Int, right: Int) -> Int { if left > right { left } else { right } }

pure largest(objects: List[object.Object], sites: Map[plan.Site]) -> Map[object.Symbol] {
  var commons: Map[object.Symbol] = {}
  for unit in objects {
    for symbol in unit.symbols[unit.first_global..] {
      if !(symbol.place is object.Common) or symbol.name in sites { continue }
      match commons.get(symbol.name) {
        Ok(known) => { commons[symbol.name] = {...known, size: larger(symbol.size, known.size), value: larger(symbol.value, known.value)} }
        Err(_) => { commons[symbol.name] = symbol }
      }
    }
  }
  commons
}

## One .bss section holding every common symbol at its largest size and alignment.
export pure part(objects: List[object.Object], sites: Map[plan.Site]) -> linker.Part {
  var symbols: List[object.Symbol] = []
  var size = 0
  var widest = 1
  for {value: common} in largest(objects, sites) {
    let align = larger(common.value, 1)
    let offset = (size + align - 1) / align * align
    symbols += [{...common, value: offset, bind: abi.STB_GLOBAL, visibility: 0, place: object.InSection(0)}]
    size = offset + common.size
    widest = larger(widest, align)
  }
  if symbols.is_empty() { return linker.Part(sections: [], symbols: [], relocations: []) }
  let storage = object.Section(name: ".bss", kind: abi.SHT_NOBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: widest, entry_size: 0, size: size, link: 0, info: 0, data: b"")
  linker.Part(sections: [storage], symbols: symbols, relocations: [[]])
}
