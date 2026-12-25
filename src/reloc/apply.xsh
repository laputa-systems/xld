##! Applies one input section's relocations. The arithmetic lives in the processor modules.

use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.layout.arrange
use src.linker.got
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.tombstone
use src.resolve.symbols

pure field_width(machine: request.Machine, kind: Int) -> Int? {
  match machine {
    request.Amd64 => amd64.width(kind)
    request.Arm64 => arm64.width(kind)
  }
}

pure encoded(machine: request.Machine, kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  match machine {
    request.Amd64 => amd64.encode(kind, before, operands)
    request.Arm64 => arm64.encode(kind, before, operands)
  }
}

# The operand S: the symbol's address, its slot's address, the table's, or the symbol's distance from the table.
pure operand(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, entry: object.Relocation) -> Result[Int, failure.LinkError] {
  let meaning = got.reference(resolution.objects[object_index].machine, entry.kind)
  if meaning is relocation.GotBase { return got.base(resolution, layout) }
  let site = symbols.definition(resolution, object_index, entry.symbol)?
  if meaning is relocation.Slot { return got.slot_address(resolution, layout, object_index, entry.symbol) }
  let target = if site == null { 0 } else { arrange.symbol_address(resolution, layout, site)? }
  if meaning is relocation.GotOffset { return Ok(target - got.base(resolution, layout)?) }
  Ok(target)
}

## The final contents of a loaded input section that has file contents.
export pure relocated(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entries = unit.relocations[section_index]
  if entries.is_empty() { return Ok(section.data) }
  let loaded = layout.addresses[object_index][section_index]
  # A section that is in the file but not in memory has its offset in its output section as P.
  var base = loaded
  if base == null { base = layout.positions[object_index][section_index] }
  if base == null { return Err(failure.malformed(unit.name, f"relocations for section {section.name}, which is not in the output")) }
  var parts: List[Bytes] = []
  var cursor = 0
  for entry in entries |> sort-by .offset {
    let width = field_width(unit.machine, entry.kind)
    if width == null { return Err(failure.unsupported(f"{unit.name}: relocation type {entry.kind} in {section.name}")) }
    if width == 0 { continue }
    if entry.offset < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
    if entry.offset + width > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
    var target = 0
    var addend = entry.addend
    if loaded != null {
      target = operand(resolution, layout, object_index, entry)?
    } else {
      let site = symbols.definition(resolution, object_index, entry.symbol)?
      if site != null and tombstone.in_debug(section.name) and tombstone.is_dead(resolution, layout, site) {
        # Other relocation kinds take S as 0, as the donor does.
        let mark = tombstone.value(unit.machine, entry.kind, section.name)
        if mark != null {
          target = mark
          addend = 0
        }
      } else if site != null {
        target = arrange.symbol_in_file(resolution, layout, site)?
      }
    }
    let before = section.data.slice(entry.offset, length: width)
    match encoded(unit.machine, entry.kind, before, relocation.Operands(symbol: target, addend: addend, place: base + entry.offset)) {
      Ok(field) => { parts += [section.data.slice(cursor, length: entry.offset - cursor), field] }
      Err(problem) => {
        let name = unit.symbols[entry.symbol].name
        return Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: entry.offset, message: f"{unit.name}:({section.name}+{entry.offset}): relocation type {entry.kind} against {name}: {problem.message}"))
      }
    }
    cursor = entry.offset + width
  }
  Ok(bytes.concat(parts + [section.data.slice(cursor)]))
}
