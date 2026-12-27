##! The table of dynamic relocations of a position-independent output that has no dynamic symbols.
##!
##! Every full-width absolute address that a symbol with an address gives, in a loaded section or in a global offset
##! table slot, becomes one entry that adds the load address to the address the link computed. The entry's two
##! addresses are relocations of the table itself, so the normal relocation pass fills them.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.pack
use src.reloc.pie

## The size of one entry: offset, type and addend.
export const ENTRY_SIZE = 24
const WORD_SIZE = 8
const OFFSET_FIELD = 0
const ADDEND_FIELD = 16
const HEX_BASE = 16
const HEX_DIGITS = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]

## The name of the output section that holds the table.
export const SECTION = ".rela.dyn"

## The part of the table and the number of its entries.
export type Table = {part: linker.Part, count: Int}

# A symbol of the linker's object that stands for an input's, and the key that makes equal ones share a slot.
type Target = {key: Str, symbol: object.Symbol}

# One entry: the section the address is stored in, where in it, and the address's symbol and addend.
type Entry = {place: Target, offset: Int, target: Target, addend: Int}

type Scan = {objects: List[object.Object], sites: Map[plan.Site], linker_names: Map[object.Place]}

pure hex(number: Int) -> Str {
  if number < HEX_BASE { return HEX_DIGITS[number] }
  hex(number / HEX_BASE) + HEX_DIGITS[number % HEX_BASE]
}

# The places the linker's own object defines its global names at.
pure defined_places(base: object.Object, later: List[Str]) -> Map[object.Place] {
  var found: Map[object.Place] = {}
  let table = base.symbols
  for index in range(base.first_global, object.symbol_count(table)) {
    let tag = object.symbol_place_tag(table, index)
    if tag == object.PLACE_UNDEFINED { continue }
    found[table.names[index]] = object.symbol_place(table, index)
  }
  for name in later { found[name] = object.ImageStart }
  found
}

# The place of the definition a global name has, or null for a weak reference nothing defines.
pure definition(scan: Scan, name: Str) -> object.Place? {
  if let Ok(site) = scan.sites.get(name) { return object.symbol_place(scan.objects[site.object].symbols, site.symbol) }
  if let Ok(place) = scan.linker_names.get(name) { return place }
  null
}

pure section_target(key: Str, value: Int, place: object.Place) -> Target {
  Target(key: key, symbol: object.Symbol(name: "", value: value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: place))
}

# The symbol of the linker's object that stands for symbol index of an input, or null when that is no address of the
# output: an absolute value, or a weak name that nothing defines.
pure address_target(scan: Scan, unit_index: Int, unit: object.Object, index: Int) -> Target? {
  let table = unit.symbols
  let name = table.names[index]
  if index >= unit.first_global {
    let place = definition(scan, name)
    if place == null or place == object.Absolute { return null }
    return Target(key: f"g:{name}", symbol: object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined))
  }
  let key = f"l:{unit_index}:{index}"
  let value = table.values[index]
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    return section_target(key, value, object.InObject(unit_index, table.sections[index]))
  }
  if tag == object.PLACE_ABSOLUTE { return null }
  if tag == object.PLACE_UNDEFINED { return null }
  let place = object.symbol_place(table, index)
  section_target(key, value, place)
}

pure refusal(unit: object.Object, section: object.Section, offset: Int, reason: Str) -> failure.LinkError {
  failure.LinkError.Overflow(input: unit.name, section: section.name, offset: offset, message: f"{unit.name}:({section.name}): {reason}")
}

pure narrow_refusal(unit: object.Object, section: object.Section, offset: Int, symbol_index: Int, kind: Str) -> failure.LinkError {
  let name = unit.symbols.names[symbol_index]
  refusal(unit, section, offset, f"{kind} relocation at offset 0x{hex(offset)} against symbol `{name}' can not be used; recompile with -fPIC")
}

## Finds the dynamic relocations that the relocations of the inputs and of the rest of the linker's object (base) need.
## A narrower absolute relocation against an address is refused. So is an address in a section that is not writable:
## with text_refused as an error in the donor's words, else as an unsupported text relocation.
## later names the symbols that parts added after base will define, all at addresses of the output.
export pure part(objects: List[object.Object], base: object.Object, later: List[Str], sites: Map[plan.Site], machine: request.Machine, text_refused: Bool) -> Result[Table, failure.LinkError] {
  let scan = Scan(objects: objects, sites: sites, linker_names: defined_places(base, later))
  let absolute = pie.absolute_64(machine)
  var entries: List[Entry] = []
  for unit_index, unit in objects + [base] {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(abi.SHF_ALLOC) == 0 or section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
      let relocations = unit.relocations[section_index]
      let entry_kinds = relocations.kinds
      let entry_offsets = relocations.offsets
      let entry_symbols = relocations.symbols
      let entry_addends = relocations.addends
      for entry_index in range(object.relocation_count(relocations)) {
        let kind_code = entry_kinds[entry_index]
        let offset = entry_offsets[entry_index]
        let symbol_index = entry_symbols[entry_index]
        let narrow = pie.narrow_absolute(machine, kind_code)
        if kind_code != absolute and narrow == null { continue }
        let target = address_target(scan, unit_index, unit, symbol_index)
        if target == null { continue }
        if narrow != null { return Err(narrow_refusal(unit, section, offset, symbol_index, narrow)) }
        if section.flags.word_and(abi.SHF_WRITE) == 0 {
          if text_refused { return Err(narrow_refusal(unit, section, offset, symbol_index, "absolute address in a read-only section")) }
          return Err(failure.unsupported(f"{unit.name}:({section.name}): text relocation"))
        }
        entries += [Entry(place: section_target(f"p:{unit_index}:{section_index}", 0, object.InObject(unit_index, section_index)), offset: offset, target: target, addend: entry_addends[entry_index])]
      }
    }
  }
  if entries.is_empty() { return Ok(Table(part: linker.Part(sections: [], symbols: [], relocations: []), count: 0)) }
  var symbols: List[object.Symbol] = []
  var known: Map[Int] = {}
  var fills: List[object.Relocation] = []
  var contents: List[Bytes] = []
  let info = pack.field(pie.relative(machine), WORD_SIZE)?
  for index, entry in entries {
    for item in [entry.place, entry.target] {
      if item.key not in known {
        known[item.key] = symbols.len()
        symbols += [item.symbol]
      }
    }
    contents += [pack.padding(WORD_SIZE)?, info, pack.padding(WORD_SIZE)?]
    let at = index * ENTRY_SIZE
    fills += [object.Relocation(offset: at + OFFSET_FIELD, kind: absolute, symbol: known.get(entry.place.key) ?? 0, addend: entry.offset)]
    fills += [object.Relocation(offset: at + ADDEND_FIELD, kind: absolute, symbol: known.get(entry.target.key) ?? 0, addend: entry.addend)]
  }
  let section = object.Section(name: SECTION, kind: abi.SHT_RELA, flags: abi.SHF_ALLOC, align: WORD_SIZE, entry_size: ENTRY_SIZE, size: entries.len() * ENTRY_SIZE, link: 0, info: 0, data: bytes.concat(contents))
  Ok(Table(part: linker.Part(sections: [section], symbols: symbols, relocations: [fills]), count: entries.len()))
}
