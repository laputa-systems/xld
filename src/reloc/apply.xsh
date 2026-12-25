##! Applies one input section's relocations. The arithmetic lives in the processor modules.

use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.layout.arrange
use src.layout.thunk_layout
use src.layout.tls as thread
use src.linker.got
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.tls as sequence
use src.reloc.tombstone
use src.resolve.symbols

type Ordered = {slot: Int, entry: object.Relocation}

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

# A branch whose direct destination is out of reach goes to the nearest thunk entry for the same destination.
pure with_thunk(layout: plan.Layout, machine: request.Machine, kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  match encoded(machine, kind, before, operands) {
    Ok(field) => Ok(field)
    Err(problem) => {
      if machine is request.Arm64 and arm64.branch(kind) {
        var out_of_range = false
        match problem {
          relocation.EncodeError.OutOfRange {..} => { out_of_range = true }
          else => ()
        }
        if out_of_range {
          let stub = thunk_layout.entry_for(layout, operands.place, operands.symbol + operands.addend)
          if stub != null {
            return encoded(machine, kind, before, relocation.Operands(symbol: stub ?? 0, addend: 0, place: operands.place))
          }
        }
      }
      Err(problem)
    }
  }
}

# The thread pointer and the block's start, from the output's PT_TLS segment.
pure frame(resolution: plan.Resolution, layout: plan.Layout, object_index: Int) -> Result[sequence.Frame, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let template = thread.segment(layout)
  if template == null { return Err(failure.unsupported(f"{unit.name}: thread-local relocation in an output without thread-local data")) }
  Ok(sequence.Frame(thread_pointer: thread.thread_pointer(unit.machine, template), block_start: thread.block_start(template)))
}

# The address of the symbol a thread-local relocation names. A weak symbol that nothing defines has no thread-local address.
pure thread_local_target(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, entry: object.Relocation) -> Result[Int, failure.LinkError] {
  let site = symbols.definition(resolution, object_index, entry.symbol)?
  if site == null { return Err(failure.unsupported(f"{resolution.objects[object_index].name}: thread-local reference to undefined weak symbol {resolution.objects[object_index].symbols[entry.symbol].name}")) }
  arrange.symbol_address(resolution, layout, site)
}

pure call_through_plt(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => amd64.call_through_plt(kind)
    request.Arm64 => arm64.call_through_plt(kind)
  }
}

# The operand S: the symbol's address, its slot's address, the table's, the symbol's distance from the table, or its
# distance from the thread pointer or the block's start.
pure operand(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, entry: object.Relocation) -> Result[Int, failure.LinkError] {
  let meaning = got.reference(resolution.objects[object_index].machine, entry.kind)
  if meaning is relocation.GotBase { return got.base(resolution, layout) }
  if meaning is relocation.TpOffset { return Ok(thread_local_target(resolution, layout, object_index, entry)? - frame(resolution, layout, object_index)?.thread_pointer) }
  if meaning is relocation.DtpOffset { return Ok(thread_local_target(resolution, layout, object_index, entry)? - frame(resolution, layout, object_index)?.block_start) }
  if meaning is relocation.Descriptor { return got.descriptor_address(resolution, layout, object_index, entry.symbol) }
  if meaning is relocation.ModuleSlot { return got.module_slot_address(resolution, layout, object_index, entry.symbol) }
  let unit = resolution.objects[object_index]
  if call_through_plt(unit.machine, entry.kind) and entry.symbol >= unit.first_global {
    let name = unit.symbols[entry.symbol].name
    if let Ok(plt_site) = resolution.plt.get(name) { return arrange.symbol_address(resolution, layout, plt_site) }
  }
  let site = symbols.definition(resolution, object_index, entry.symbol)?
  if meaning is relocation.Slot { return got.slot_address(resolution, layout, object_index, entry.symbol) }
  if meaning is relocation.TpSlot { return got.tp_slot_address(resolution, layout, object_index, entry.symbol) }
  let target = if site == null { 0 } else { arrange.symbol_address(resolution, layout, site)? }
  if meaning is relocation.GotOffset { return Ok(target - got.base(resolution, layout)?) }
  Ok(target)
}

# Rewrites the sequence that entries[index] starts, which the compiler wrote for a more general access than this output needs.
pure rewritten(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int, entries: List[object.Relocation], index: Int) -> Result[sequence.Patch, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entry = entries[index]
  let target = if sequence.uses_symbol(unit.machine, entry.kind) { thread_local_target(resolution, layout, object_index, entry)? } else { 0 }
  match sequence.rewrite(unit.machine, section.data, entries, index, target, frame(resolution, layout, object_index)?) {
    Ok(patch) => Ok(patch)
    Err(sequence.Rejected.OutOfRange {..}) => Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: entry.offset, message: f"{unit.name}:({section.name}+{entry.offset}): relocation type {entry.kind}: offset from the thread pointer does not fit"))
    Err(problem) => Err(failure.malformed(unit.name, f"({section.name}+{entry.offset}): relocation type {entry.kind}: {problem.message}"))
  }
}

## The final contents of a loaded input section that has file contents.
export pure relocated(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entries = unit.relocations[section_index]
  if entries.is_empty() { return Ok(section.data) }
  let dynamic = resolution.output_kind is request.Pie or resolution.output_kind is request.Shared
  let loaded = layout.addresses[object_index][section_index]
  # A section that is in the file but not in memory has its offset in its output section as P.
  var base = loaded
  if base == null { base = layout.positions[object_index][section_index] }
  if base == null { return Err(failure.malformed(unit.name, f"relocations for section {section.name}, which is not in the output")) }
  var parts: List[Bytes] = []
  var cursor = 0
  let ordered = entries |> sort-by .offset
  var position = 0
  while position < ordered.len() {
    let entry = ordered[position]
    if !dynamic and sequence.rewrites(unit.machine, section.data, entry) {
      let patch = rewritten(resolution, layout, object_index, section_index, ordered, position)?
      if patch.start < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
      if patch.start + patch.contents.len() > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
      parts += [section.data.slice(cursor, length: patch.start - cursor), patch.contents]
      cursor = patch.start + patch.contents.len()
      position += 1 + patch.absorbed
      continue
    }
    position += 1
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
        let meaning = got.reference(unit.machine, entry.kind)
        # A thread-local offset in debugging information is relative to the thread pointer or the block, as in code.
        target = if meaning is relocation.TpOffset or meaning is relocation.DtpOffset { operand(resolution, layout, object_index, entry)? } else { arrange.symbol_in_file(resolution, layout, site)? }
      }
    }
    let before = section.data.slice(entry.offset, length: width)
    let operands = relocation.Operands(symbol: target, addend: addend, place: base + entry.offset)
    let result = if loaded != null { with_thunk(layout, unit.machine, entry.kind, before, operands) } else { encoded(unit.machine, entry.kind, before, operands) }
    match result {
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

## The relocation type each input relocation is emitted with under --emit-relocs: a rewritten instruction sequence is
## described by the types of the instructions written there, or R_*_NONE when no relocation describes one.
export pure emitted_kinds(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int) -> Result[List[Int], failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entries = unit.relocations[section_index]
  var kinds = [entry.kind for entry in entries]
  var ordered: List[Ordered] = []
  for slot, entry in entries { ordered += [Ordered(slot: slot, entry: entry)] }
  let sorted = ordered |> sort-by { |item| item.entry.offset }
  let mapped = [item.entry for item in sorted]
  var position = 0
  while position < sorted.len() {
    let entry = sorted[position].entry
    if sequence.rewrites(unit.machine, section.data, entry) {
      let patch = rewritten(resolution, layout, object_index, section_index, mapped, position)?
      let replacements = sequence.emitted_kinds(unit.machine, mapped, position, patch.absorbed)
      if position + 1 + patch.absorbed > sorted.len() { return Err(failure.malformed(unit.name, f"a relocation sequence in {section.name} lies outside the section")) }
      for offset, kind in replacements { kinds[sorted[position + offset].slot] = kind }
      position += 1 + patch.absorbed
      continue
    }
    position += 1
  }
  Ok(kinds)
}
