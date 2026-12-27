##! The global offset table: one 8-byte slot for each symbol that a relocation reaches through it.
##! Each slot holds an absolute relocation against its symbol, so the normal relocation pass fills it.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.tls

const SLOT_SIZE = 8
const TABLE_SYMBOL = "_GLOBAL_OFFSET_TABLE_"
const TABLE_SECTION = ".got"
const STV_HIDDEN = 2

## What the operand S of a relocation of the processor stands for.
export pure reference(machine: request.Machine, kind: Int) -> relocation.Reference {
  match machine {
    request.Amd64 => amd64.reference(kind)
    request.Arm64 => arm64.reference(kind)
  }
}

# The relocation that fills a slot: the symbol's address, or for a thread-pointer slot its offset from the thread pointer.
pure fill_kind(machine: request.Machine, meaning: relocation.Reference) -> Int {
  match machine {
    request.Amd64 => if meaning is relocation.TpSlot { amd64.R_X86_64_TPOFF64 } else { amd64.R_X86_64_64 }
    request.Arm64 => if meaning is relocation.TpSlot { arm64.R_AARCH64_TLS_TPREL64 } else { arm64.R_AARCH64_ABS64 }
  }
}

## The key of a symbol in plan.Resolution.slots. A local symbol and a global name never share one.
export pure key(unit: object.Object, object_index: Int, symbol_index: Int) -> Str {
  if symbol_index < unit.first_global { f"l:{object_index}:{symbol_index}" } else { f"g:{unit.symbols.names[symbol_index]}" }
}

## The key of a symbol's thread-pointer slot, which a symbol may have besides its slot for the address.
export pure tp_key(unit: object.Object, object_index: Int, symbol_index: Int) -> Str {
  f"t:{key(unit, object_index, symbol_index)}"
}

## The key of a symbol's two-word thread-local descriptor.
export pure descriptor_key(unit: object.Object, object_index: Int, symbol_index: Int) -> Str {
  f"x:{key(unit, object_index, symbol_index)}"
}

## The key of a symbol's two-word local-dynamic module block.
export pure module_key(unit: object.Object, object_index: Int, symbol_index: Int) -> Str {
  f"m:{key(unit, object_index, symbol_index)}"
}

## The key of a symbol's two-word general-dynamic block.
export pure tlsgd_key(unit: object.Object, object_index: Int, symbol_index: Int) -> Str {
  f"gd:{key(unit, object_index, symbol_index)}"
}

## Whether a local-dynamic sequence will be rewritten in place, so its module block needs no slot.
export pure relaxes_tlsld(machine: request.Machine, kind: request.OutputKind, relax: Bool) -> Bool {
  machine == request.Amd64 and relax and (kind is request.Pie or kind is request.Exec)
}

pure dtpoff_kind(machine: request.Machine) -> Int {
  match machine {
    request.Amd64 => amd64.R_X86_64_DTPOFF64
    request.Arm64 => arm64.R_AARCH64_TLS_DTPREL64
  }
}

# A slot that only reserves table space has no symbol of its own.
pure placeholder() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.Absolute)
}

# A slot's symbol in the linker's object: a global is referred to by name and may be undefined and weak,
# a local symbol is a symbol of the linker's object that points into the section of its own object.
pure slot_symbol(unit: object.Object, object_index: Int, symbol_index: Int) -> object.Symbol {
  let table = unit.symbols
  if symbol_index >= unit.first_global {
    return object.Symbol(name: table.names[symbol_index], value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)
  }
  let tag = object.symbol_place_tag(table, symbol_index)
  var place = object.Undefined
  if tag == object.PLACE_IN_SECTION {
    place = object.InObject(object_index, table.sections[symbol_index])
  } else {
    place = object.symbol_place(table, symbol_index)
  }
  let discarded = object.symbol_discarded_from(table, symbol_index)
  object.Symbol(
    name: table.names[symbol_index],
    value: table.values[symbol_index],
    size: table.sizes[symbol_index],
    bind: object.symbol_bind(table, symbol_index),
    kind: object.symbol_kind(table, symbol_index),
    visibility: 0,
    place: place,
    suffix: object.symbol_suffix(table, symbol_index),
    variant_pcs: object.symbol_variant_pcs(table, symbol_index),
    discarded_from: discarded,
  )
}

# The symbols that have a slot in order of first reference, and whether the table's address is needed.
# A null fill reserves space that the dynamic linker fills: a thread-local descriptor or module block.
type Table = {slots: Map[Int], symbols: List[object.Symbol], fills: List[Int?], base_needed: Bool}

pure collect(objects: List[object.Object], machine: request.Machine, dynamic: Bool, relax_tlsld: Bool = false) -> Table {
  var table = Table(slots: {}, symbols: [], fills: [], base_needed: false)
  for object_index, unit in objects {
    for section_index, entries in unit.relocations {
      if unit.sections[section_index].flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let entry_kinds = entries.kinds
      let entry_offsets = entries.offsets
      let entry_symbols = entries.symbols
      for entry_index in range(object.relocation_count(entries)) {
        let kind_code = entry_kinds[entry_index]
        let symbol_index = entry_symbols[entry_index]
        let meaning = reference(machine, kind_code)
        if meaning is relocation.GotBase or meaning is relocation.GotOffset { table.base_needed = true }
        if meaning is relocation.Descriptor or meaning is relocation.ModuleSlot {
          if !dynamic { continue }
          if meaning is relocation.ModuleSlot and relax_tlsld { continue }
          let name = if meaning is relocation.Descriptor { descriptor_key(unit, object_index, symbol_index) } else { module_key(unit, object_index, symbol_index) }
          if name in table.slots { continue }
          table.slots[name] = table.symbols.len()
          table.symbols += [placeholder(), placeholder()]
          table.fills += [null, null]
          continue
        }
        if meaning is relocation.TlsGd {
          if !dynamic { continue }
          let name = tlsgd_key(unit, object_index, symbol_index)
          if name in table.slots { continue }
          table.slots[name] = table.symbols.len()
          table.symbols += [placeholder(), slot_symbol(unit, object_index, symbol_index)]
          table.fills += [null, dtpoff_kind(machine)]
          continue
        }
        if !(meaning is relocation.Slot or meaning is relocation.SlotOffset or meaning is relocation.TpSlot) { continue }
        # A load that is rewritten to an immediate move never reads the slot. A dynamic output keeps its dynamic form.
        if !dynamic {
          let rewritten = tls.rewrites(machine, unit.sections[section_index].data, kind_code, entry_offsets[entry_index])
          if rewritten { continue }
        }
        let name = if meaning is relocation.TpSlot { tp_key(unit, object_index, symbol_index) } else { key(unit, object_index, symbol_index) }
        if name in table.slots { continue }
        table.slots[name] = table.symbols.len()
        table.symbols += [slot_symbol(unit, object_index, symbol_index)]
        table.fills += [fill_kind(machine, meaning)]
      }
    }
  }
  table
}

## The slot number of every symbol that has one.
export pure slots(objects: List[object.Object], machine: request.Machine, dynamic: Bool = false, relax_tlsld: Bool = false) -> Map[Int] {
  collect(objects, machine, dynamic, relax_tlsld).slots
}

pure refers_to_table(objects: List[object.Object], sites: Map[plan.Site]) -> Bool {
  if TABLE_SYMBOL in sites { return false }
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if table.names[index] != TABLE_SYMBOL { continue }
      let tag = object.symbol_place_tag(table, index)
      if tag == object.PLACE_UNDEFINED { return true }
    }
  }
  false
}

## The table .got, and _GLOBAL_OFFSET_TABLE_ at its start when something refers to the table's address; on x86-64 its
## place is the start of .got.plt. A table with no slot that is still needed has one reserved slot, so that the section exists.
export pure part(objects: List[object.Object], sites: Map[plan.Site], machine: request.Machine, dynamic: Bool = false, relax_tlsld: Bool = false) -> linker.Part {
  let table = collect(objects, machine, dynamic, relax_tlsld)
  let named = refers_to_table(objects, sites)
  if table.symbols.is_empty() and !table.base_needed and !named { return linker.Part(sections: [], symbols: [], relocations: []) }
  let count = if table.symbols.is_empty() { 1 } else { table.symbols.len() }
  let size = count * SLOT_SIZE
  let section = object.Section(name: TABLE_SECTION, kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: SLOT_SIZE, entry_size: SLOT_SIZE, size: size, link: 0, info: 0, data: bytes.concat([b"\0\0\0\0\0\0\0\0" for _ in range(count)]))
  var fills: List[object.Relocation] = []
  for index in range(table.symbols.len()) {
    let kind = table.fills[index]
    if kind != null { fills += [object.Relocation(offset: index * SLOT_SIZE, kind: kind ?? 0, symbol: index, addend: 0)] }
  }
  var symbols = table.symbols
  if TABLE_SYMBOL not in sites {
    let place = if machine == request.Amd64 and dynamic { object.ChunkStart(".got.plt") } else { object.ChunkStart(TABLE_SECTION) }
    symbols += [object.Symbol(name: TABLE_SYMBOL, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: place)]
  }
  linker.Part(sections: [section], symbols: symbols, relocations: [fills])
}

# The address of the table's slots. The linker's object is the last of the resolution's objects.
pure table(resolution: plan.Resolution, layout: plan.Layout) -> Result[Int, failure.LinkError] {
  let owner = resolution.objects.len() - 1
  let unit = resolution.objects[owner]
  for index, section in unit.sections {
    if unit.name != "<linker>" or section.name != TABLE_SECTION { continue }
    let address = layout.addresses[owner][index]
    if address == null { return Err(failure.unsupported("global offset table that is not loaded")) }
    return Ok(address)
  }
  Err(failure.unsupported("relocation against the global offset table, which the output does not have"))
}

## The address the table's offset base has: `_GLOBAL_OFFSET_TABLE_`, which on a dynamic x86-64 output is the start of
## `.got.plt` and otherwise the start of `.got`.
export pure base(resolution: plan.Resolution, layout: plan.Layout) -> Result[Int, failure.LinkError] {
  let owner = resolution.objects.len() - 1
  let unit = resolution.objects[owner]
  let dynamic = resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.Exec
  if unit.machine == request.Amd64 and dynamic {
    for index, section in unit.sections {
      if unit.name != "<linker>" or section.name != ".got.plt" { continue }
      let address = layout.addresses[owner][index]
      if address == null { return Err(failure.unsupported("global offset table that is not loaded")) }
      return Ok(address)
    }
  }
  table(resolution, layout)
}

pure address_of(resolution: plan.Resolution, layout: plan.Layout, unit: object.Object, name: Str, symbol_name: Str) -> Result[Int, failure.LinkError] {
  match resolution.slots.get(name) {
    Ok(slot) => Ok(table(resolution, layout)? + slot * SLOT_SIZE)
    Err(_) => Err(failure.unsupported(f"{unit.name}: global offset table slot for {symbol_name}, which has none"))
  }
}

## The address of the slot of symbol symbol_index of object object_index.
export pure slot_address(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  address_of(resolution, layout, unit, key(unit, object_index, symbol_index), unit.symbols.names[symbol_index])
}

## The address of the thread-pointer slot of symbol symbol_index of object object_index.
export pure tp_slot_address(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  address_of(resolution, layout, unit, tp_key(unit, object_index, symbol_index), unit.symbols.names[symbol_index])
}

## The address of the thread-local descriptor of symbol symbol_index of object object_index.
export pure descriptor_address(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  address_of(resolution, layout, unit, descriptor_key(unit, object_index, symbol_index), unit.symbols.names[symbol_index])
}

## The address of the local-dynamic module block of symbol symbol_index of object object_index.
export pure module_slot_address(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  address_of(resolution, layout, unit, module_key(unit, object_index, symbol_index), unit.symbols.names[symbol_index])
}

## The address of the general-dynamic block of symbol symbol_index of object object_index.
export pure tlsgd_address(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  address_of(resolution, layout, unit, tlsgd_key(unit, object_index, symbol_index), unit.symbols.names[symbol_index])
}
