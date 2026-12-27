##! Applies one input section's relocations. The arithmetic lives in the processor modules.

use src.contracts.abi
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
use src.version.names as symnames

pure field_width(machine: request.Machine, kind: Int) -> Int? {
  match machine {
    request.Amd64 => amd64.width(kind)
    request.Arm64 => arm64.width(kind)
  }
}

pure relocation_name(machine: request.Machine, kind: Int) -> Str {
  match machine {
    request.Amd64 => amd64.name(kind)
    request.Arm64 => arm64.name(kind)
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
pure thread_local_target(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let site = symbols.definition(resolution, object_index, symbol_index)?
  if site == null { return Ok(0) }
  arrange.symbol_address(resolution, layout, site)
}

# Whether a reference names a weak symbol that no definition or import reaches: its address is zero.
pure unresolved_weak(resolution: plan.Resolution, object_index: Int, symbol_index: Int) -> Bool {
  let unit = resolution.objects[object_index]
  let table = unit.symbols
  if symbol_index < unit.first_global { return false }
  if symbol_index >= table.values.len() { return false }
  let flags = table.flags[symbol_index]
  if flags / 2048 != object.PLACE_UNDEFINED { return false }
  if flags % 16 != abi.STB_WEAK { return false }
  let name = symnames.symbol_key_at(table, symbol_index)
  name not in resolution.sites and name not in resolution.imports
}

pure call_through_plt(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => amd64.call_through_plt(kind)
    request.Arm64 => arm64.call_through_plt(kind)
  }
}

# The operand S: the symbol's address, its slot's address, the table's, the symbol's distance from the table, or its
# distance from the thread pointer or the block's start.
pure operand(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, kind: Int, symbol_index: Int) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let table = unit.symbols
  let meaning = got.reference(unit.machine, kind)
  if meaning is relocation.GotBase { return got.base(resolution, layout) }
  if meaning is relocation.TpOffset or meaning is relocation.DtpOffset {
    let site = symbols.definition(resolution, object_index, symbol_index)?
    let dynamic = resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.Exec
    if site == null {
      if dynamic or resolution.allow_undefined { return Ok(0) }
      return Err(failure.unsupported(f"{unit.name}: thread-local reference to undefined weak symbol {table.names[symbol_index]}"))
    }
    let target = arrange.symbol_address(resolution, layout, site)?
    let thread_frame = frame(resolution, layout, object_index)?
    if meaning is relocation.TpOffset { return Ok(target - thread_frame.thread_pointer) }
    return Ok(target - thread_frame.block_start)
  }
  if meaning is relocation.Descriptor { return got.descriptor_address(resolution, layout, object_index, symbol_index) }
  if meaning is relocation.ModuleSlot { return got.module_slot_address(resolution, layout, object_index, symbol_index) }
  if meaning is relocation.TlsGd { return got.tlsgd_address(resolution, layout, object_index, symbol_index) }
  var target = 0
  var through_plt = false
  let plt_call = call_through_plt(unit.machine, kind)
  if plt_call {
    if symbol_index >= unit.first_global {
      let name = table.names[symbol_index]
      if let Ok(plt_site) = resolution.plt.get(name) {
        target = arrange.symbol_address(resolution, layout, plt_site)?
        through_plt = true
      }
    }
  }
  if !through_plt {
    let site = symbols.definition(resolution, object_index, symbol_index)?
    if meaning is relocation.Slot { return got.slot_address(resolution, layout, object_index, symbol_index) }
    if meaning is relocation.SlotOffset {
      let slot = got.slot_address(resolution, layout, object_index, symbol_index)?
      return Ok(slot - got.base(resolution, layout)?)
    }
    if meaning is relocation.TpSlot { return got.tp_slot_address(resolution, layout, object_index, symbol_index) }
    if meaning is relocation.SymbolSize {
      if site == null { return Ok(0) }
      let chosen = site ?? plan.Site(object: 0, symbol: 0)
      return Ok(object.symbol_size(resolution.objects[chosen.object].symbols, chosen.symbol))
    }
    target = if site == null { 0 } else { arrange.symbol_address(resolution, layout, site)? }
  }
  if meaning is relocation.GotOffset { return Ok(target - got.base(resolution, layout)?) }
  Ok(target)
}

# Rewrites the sequence that entries[index] starts, which the compiler wrote for a more general access than this output needs.
pure rewritten(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int, entries: List[object.Relocation], index: Int) -> Result[sequence.Patch, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entry = entries[index]
  let target = if sequence.uses_symbol(unit.machine, entry.kind) { thread_local_target(resolution, layout, object_index, entry.symbol)? } else { 0 }
  match sequence.rewrite(unit.machine, section.data, entries, index, target, frame(resolution, layout, object_index)?) {
    Ok(patch) => Ok(patch)
    Err(sequence.Rejected.OutOfRange {..}) => Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: entry.offset, message: f"{unit.name}:({section.name}+{entry.offset}): relocation type {entry.kind}: offset from the thread pointer does not fit"))
    Err(problem) => Err(failure.malformed(unit.name, f"({section.name}+{entry.offset}): relocation type {entry.kind}: {problem.message}"))
  }
}

type RelaxPatch = {start: Int, contents: Bytes, absorbed: Int}

const AMD64_PC32 = 2
const AMD64_TLSLD = 20
const ARM64_NONE = 0
const ARM64_ADR_PREL_LO21 = 274
const ARM64_ADR_PREL_PG_HI21 = 275
const ARM64_ADR_GOT_PAGE = 311
const ARM64_LD64_GOT_LO12_NC = 312
const ARM64_ADD_ABS_LO12_NC = 277
const STT_GNU_IFUNC = 10

pure linktime_site(resolution: plan.Resolution, object_index: Int, symbol_index: Int) -> Result[plan.Site?, failure.LinkError] {
  let site = symbols.definition(resolution, object_index, symbol_index)?
  if site == null { return Ok(null) }
  let chosen = site ?? plan.Site(object: 0, symbol: 0)
  let unit = resolution.objects[chosen.object]
  let table = unit.symbols
  let kind = object.symbol_kind(table, chosen.symbol)
  if kind == STT_GNU_IFUNC { return Ok(null) }
  let tag = object.symbol_place_tag(table, chosen.symbol)
  if tag == object.PLACE_ABSOLUTE {
    if resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.StaticPie { return Ok(null) }
  }
  if resolution.output_kind == request.Shared {
    let visibility = object.symbol_visibility(table, chosen.symbol)
    let visible = visibility == 0 or visibility == 3
    let bind = object.symbol_bind(table, chosen.symbol)
    if bind == abi.STB_GLOBAL or bind == abi.STB_WEAK {
      if visible { return Ok(null) }
    }
  }
  if unit.name == "<linker>" {
    if tag == object.PLACE_IN_SECTION {
      let section = table.sections[chosen.symbol]
      let name = unit.sections[section].name
      if name == ".plt" or name == ".copyrel" or name == ".copyrel.rel.ro" { return Ok(null) }
    }
  }
  Ok(site)
}

pure got_relaxation(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int, table: object.RelocationColumns, slot: Int, next_slot: Int) -> Result[RelaxPatch?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let kind = table.kinds[slot]
  let offset = table.offsets[slot]
  let symbol_index = table.symbols[slot]
  let addend = table.addends[slot]
  let loaded = layout.addresses[object_index][section_index]
  if loaded == null { return Ok(null) }
  let base = loaded ?? 0
  match unit.machine {
    request.Amd64 => {
      if kind != 41 and kind != 42 and kind != 43 { return Ok(null) }
      if offset < 3 { return Ok(null) }
      guard let site = linktime_site(resolution, object_index, symbol_index)? else { return Ok(null) }
      let target = arrange.symbol_address(resolution, layout, site)?
      let context = section.data.slice(offset - 3, length: 3)
      let prefix = amd64.relax_got_prefix(kind, context)
      if prefix == null { return Ok(null) }
      match encoded(request.Amd64, AMD64_PC32, b"\0\0\0\0", relocation.Operands(symbol: target, addend: addend, place: base + offset)) {
        Ok(disp) => {
          let length = amd64.relax_got_prefix_len(kind)
          Ok(RelaxPatch(start: offset - length, contents: bytes.concat([prefix ?? b"", disp]), absorbed: 0))
        }
        Err(_) => Ok(null)
      }
    }
    request.Arm64 => {
      if !resolution.relax { return Ok(null) }
      if kind != ARM64_ADR_GOT_PAGE and kind != ARM64_ADR_PREL_PG_HI21 { return Ok(null) }
      if next_slot < 0 { return Ok(null) }
      let next_offset = table.offsets[next_slot]
      let next_kind = table.kinds[next_slot]
      let paired_kind = if kind == ARM64_ADR_GOT_PAGE { ARM64_LD64_GOT_LO12_NC } else { ARM64_ADD_ABS_LO12_NC }
      if next_offset != offset + 4 or next_kind != paired_kind or table.symbols[next_slot] != symbol_index or table.addends[next_slot] != addend { return Ok(null) }
      if kind == ARM64_ADR_GOT_PAGE and addend != 0 { return Ok(null) }
      if offset + 8 > section.data.len() { return Ok(null) }
      guard let site = linktime_site(resolution, object_index, symbol_index)? else { return Ok(null) }
      let target = arrange.symbol_address(resolution, layout, site)? + addend
      let high = section.data.slice(offset, length: 4)
      let low = section.data.slice(offset + 4, length: 4)
      let patched = if kind == ARM64_ADR_GOT_PAGE {
        arm64.relax_got_pair(high, low, target, base + offset)
      } else {
        arm64.relax_address_pair(high, low, target, base + offset)
      }
      match patched {
        Ok(replacement) => {
          if replacement == null { return Ok(null) }
          Ok(RelaxPatch(start: offset, contents: replacement ?? b"", absorbed: 1))
        }
        Err(_) => Ok(null)
      }
    }
  }
}

pure rewrites_here(machine: request.Machine, output_kind: request.OutputKind, relax: Bool, data: Bytes, kind: Int, offset: Int) -> Bool {
  if !sequence.rewrites(machine, data, kind, offset) { return false }
  let dynamic = output_kind is request.Pie or output_kind is request.Shared or output_kind is request.Exec
  if !dynamic { return true }
  kind == AMD64_TLSLD and got.relaxes_tlsld(machine, output_kind, relax)
}

## The final contents of a loaded input section that has file contents.
export pure relocated(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int) -> Result[Bytes, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let table = unit.relocations[section_index]
  let count = object.relocation_count(table)
  if count == 0 { return Ok(section.data) }
  let loaded = layout.addresses[object_index][section_index]
  # A section that is in the file but not in memory has its offset in its output section as P.
  var base = loaded
  if base == null { base = layout.positions[object_index][section_index] }
  if base == null { return Err(failure.malformed(unit.name, f"relocations for section {section.name}, which is not in the output")) }
  let machine = unit.machine
  let is_amd64 = machine is request.Amd64
  let relax = resolution.relax
  let output_kind = resolution.output_kind
  let dynamic = output_kind is request.Pie or output_kind is request.Shared or output_kind is request.Exec
  let debug_section = tombstone.in_debug(section.name)
  var out = section.data
  var cursor = 0
  let offsets = table.offsets
  let kinds = table.kinds
  let reloc_symbols = table.symbols
  let addends = table.addends
  let sorted = ordered_by_offset(table)
  let order = if sorted { [] } else { [index for index in range(count)] |> sort-by { |index| offsets[index] } }
  var records: List[object.Relocation]? = null
  var max_kind = 0
  for kind in kinds { if kind > max_kind { max_kind = kind } }
  # Per-kind results cached across the section's relocations: -1 unknown, -2 unsupported width.
  var widths = [-1 for _ in range(max_kind + 1)]
  var classes = [-1 for _ in range(max_kind + 1)]
  var position = 0
  while position < count {
    let slot = if sorted { position } else { order[position] }
    let offset = offsets[slot]
    let kind = kinds[slot]
    let symbol_index = reloc_symbols[slot]
    let addend = addends[slot]
    let next_slot = if position + 1 >= count { -1 } else if sorted { position + 1 } else { order[position + 1] }
    let got_candidate = (is_amd64 and (kind == 41 or kind == 42 or kind == 43)) or (!is_amd64 and relax and (kind == 311 or kind == 275))
    let relaxed_got = if got_candidate { got_relaxation(resolution, layout, object_index, section_index, table, slot, next_slot)? } else { null }
    if relaxed_got != null {
      let patch = relaxed_got ?? RelaxPatch(start: 0, contents: b"", absorbed: 0)
      if patch.start < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
      if patch.start + patch.contents.len() > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
      out = bytes.with_bytes(out, patch.start, patch.contents) ?? out
      cursor = patch.start + patch.contents.len()
      position += 1 + patch.absorbed
      continue
    }
    let tls_kind = (is_amd64 and (kind == 19 or kind == 20 or kind == 22 or kind == 34 or kind == 35)) or (!is_amd64 and (kind == 513 or kind == 562 or kind == 563 or kind == 564 or kind == 569))
    var sequence_rewrite = false
    if tls_kind {
      let sequence_rewritten = sequence.rewrites(machine, section.data, kind, offset)
      if sequence_rewritten {
        if !dynamic {
          sequence_rewrite = true
        } else {
          if output_kind is request.Exec {
            match linktime_site(resolution, object_index, symbol_index) {
              Ok(site) => if site != null { sequence_rewrite = true }
              Err(_) => ()
            }
          }
          if !sequence_rewrite {
            if kind == 20 {
              if got.relaxes_tlsld(machine, output_kind, relax) { sequence_rewrite = true }
            }
          }
        }
      }
    }
    if sequence_rewrite {
      if records == null {
        var loaded_records: List[object.Relocation] = []
        for at in range(count) {
          loaded_records += [object.relocation_at(table, if sorted { at } else { order[at] })]
        }
        records = loaded_records
      }
      let mapped = records ?? []
      let patch = rewritten(resolution, layout, object_index, section_index, mapped, position)?
      if patch.start < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
      if patch.start + patch.contents.len() > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
      out = bytes.with_bytes(out, patch.start, patch.contents) ?? out
      cursor = patch.start + patch.contents.len()
      position += 1 + patch.absorbed
      continue
    }
    position += 1
    var width = widths[kind]
    if width == -1 {
      let found = field_width(machine, kind)
      width = if found == null { -2 } else { found ?? 0 }
      widths[kind] = width
    }
    if width == -2 { return Err(failure.unsupported(f"{unit.name}: relocation type {kind} in {section.name}")) }
    if width == 0 { continue }
    if offset < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
    if offset + width > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
    var target = 0
    var entry_addend = addend
    if loaded != null {
      target = operand(resolution, layout, object_index, kind, symbol_index)?
    } else {
      let symbol_table = unit.symbols
      var dead_target = symbol_index == 0
      if !dead_target {
        if symbol_index >= unit.first_global {
          let discarded = object.symbol_discarded_from(symbol_table, symbol_index)
          dead_target = discarded != null
        }
      }
      if dead_target {
        if debug_section {
          let mark = tombstone.value(machine, kind, section.name)
          if mark != null {
            target = mark
            entry_addend = 0
          }
        }
      } else {
        let site = symbols.definition(resolution, object_index, symbol_index)?
        var dead_site = false
        if site != null and debug_section {
          let chosen = site ?? plan.Site(object: 0, symbol: 0)
          let chosen_table = resolution.objects[chosen.object].symbols
          let tag = object.symbol_place_tag(chosen_table, chosen.symbol)
          if tag == object.PLACE_IN_SECTION {
            let target = chosen_table.sections[chosen.symbol]
            dead_site = layout.addresses[chosen.object][target] == null and layout.positions[chosen.object][target] == null
          } else if tag == object.PLACE_IN_OBJECT {
            let owner = chosen_table.sections[chosen.symbol]
            let subsections = chosen_table.subsections
            let target = if subsections != null { subsections[chosen.symbol] } else { -1 }
            dead_site = layout.addresses[owner][target] == null and layout.positions[owner][target] == null
          }
        }
        if dead_site {
          # Other relocation kinds take S as 0, as the donor does.
          let mark = tombstone.value(machine, kind, section.name)
          if mark != null {
            target = mark
            entry_addend = 0
          }
        } else if site != null {
          var kind_class = classes[kind]
          if kind_class == -1 {
            let meaning = got.reference(machine, kind)
            kind_class = if meaning is relocation.SymbolSize { 1 } else if meaning is relocation.TpOffset or meaning is relocation.DtpOffset { 2 } else { 0 }
            classes[kind] = kind_class
          }
          if kind_class == 1 {
            let chosen = site ?? plan.Site(object: 0, symbol: 0)
            target = object.symbol_size(resolution.objects[chosen.object].symbols, chosen.symbol)
          } else if kind_class == 2 {
            # A thread-local offset in debugging information is relative to the thread pointer or the block, as in code.
            target = operand(resolution, layout, object_index, kind, symbol_index)?
          } else {
            target = arrange.symbol_in_file(resolution, layout, site)?
          }
        }
      }
    }
    let before = section.data.slice(offset, length: width)
    let operands = relocation.Operands(symbol: target, addend: entry_addend, place: base + offset, weak_undefined: unresolved_weak(resolution, object_index, symbol_index))
    let result = if loaded != null { with_thunk(layout, machine, kind, before, operands) } else if is_amd64 { amd64.encode(kind, before, operands) } else { arm64.encode(kind, before, operands) }
    match result {
      Ok(field) => { out = bytes.with_bytes(out, offset, field) ?? out }
      Err(problem) => {
        let name = unit.symbols.names[symbol_index]
        let detail = match problem {
          relocation.EncodeError.OutOfRange {..} => f"relocation {relocation_name(machine, kind)} against {name} out of range: {problem.message}"
          else => f"relocation type {kind} against {name}: {problem.message}"
        }
        return Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: offset, message: f"{unit.name}:({section.name}): {detail}"))
      }
    }
    cursor = offset + width
  }
  Ok(out)
}

pure ordered_by_offset(table: object.RelocationColumns) -> Bool {
  var previous = -1
  for offset in table.offsets {
    if offset < previous { return false }
    previous = offset
  }
  true
}

pure might_relax(machine: request.Machine, relax: Bool, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind == 41 or kind == 42 or kind == 43
    request.Arm64 => relax and (kind == ARM64_ADR_GOT_PAGE or kind == ARM64_ADR_PREL_PG_HI21)
  }
}

pure relaxable_sequence(resolution: plan.Resolution, object_index: Int, section: object.Section, kind: Int, offset: Int, symbol_index: Int) -> Bool {
  if !sequence.rewrites(resolution.objects[object_index].machine, section.data, kind, offset) { return false }
  if !(resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.Exec) { return true }
  if resolution.output_kind is request.Exec {
    match linktime_site(resolution, object_index, symbol_index) {
      Ok(site) => return site != null
      Err(_) => return false
    }
  }
  false
}

## The relocation type each input relocation is emitted with under --emit-relocs: a rewritten instruction sequence is
## described by the types of the instructions written there, or R_*_NONE when no relocation describes one.
export pure emitted_kinds(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int) -> Result[List[Int], failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let table = unit.relocations[section_index]
  let count = object.relocation_count(table)
  if count == 0 { return Ok([]) }
  let offsets = table.offsets
  let kinds = table.kinds
  var result_kinds = table.kinds
  let sorted = ordered_by_offset(table)
  let order = if sorted { [index for index in range(count)] } else { [index for index in range(count)] |> sort-by { |index| offsets[index] } }
  var records: List[object.Relocation]? = null
  var position = 0
  while position < count {
    let slot = if sorted { position } else { order[position] }
    let kind = kinds[slot]
    let offset = offsets[slot]
    let symbol_index = table.symbols[slot]
    if let origin = object.relocation_source(table, slot) {
      result_kinds[slot] = origin.kind
      position += 1
      continue
    }
    if relaxable_sequence(resolution, object_index, section, kind, offset, symbol_index) or rewrites_here(unit.machine, resolution.output_kind, resolution.relax, section.data, kind, offset) {
      if records == null {
        var loaded_records: List[object.Relocation] = []
        for at in range(count) {
          loaded_records += [object.relocation_at(table, order[at])]
        }
        records = loaded_records
      }
      let mapped = records ?? []
      let patch = rewritten(resolution, layout, object_index, section_index, mapped, position)?
      let replacements = sequence.emitted_kinds(unit.machine, kind, patch.absorbed)
      if position + 1 + patch.absorbed > count { return Err(failure.malformed(unit.name, f"a relocation sequence in {section.name} lies outside the section")) }
      for offset, replacement in replacements { result_kinds[order[position + offset]] = replacement }
      position += 1 + patch.absorbed
      continue
    }
    let next_slot = if position + 1 >= count { -1 } else { order[position + 1] }
    let relaxed_got = if might_relax(unit.machine, resolution.relax, kind) { got_relaxation(resolution, layout, object_index, section_index, table, slot, next_slot)? } else { null }
    if relaxed_got != null {
      let patch = relaxed_got ?? RelaxPatch(start: 0, contents: b"", absorbed: 0)
      if position + 1 + patch.absorbed > count { return Err(failure.malformed(unit.name, f"a relaxation in {section.name} lies outside the section")) }
      if unit.machine == request.Amd64 {
        result_kinds[slot] = AMD64_PC32
      } else if kind == ARM64_ADR_GOT_PAGE {
        result_kinds[slot] = ARM64_ADR_PREL_PG_HI21
        result_kinds[order[position + 1]] = ARM64_ADD_ABS_LO12_NC
      } else {
        result_kinds[slot] = ARM64_NONE
        result_kinds[order[position + 1]] = ARM64_ADR_PREL_LO21
      }
      position += 1 + patch.absorbed
      continue
    }
    position += 1
  }
  Ok(result_kinds)
}
