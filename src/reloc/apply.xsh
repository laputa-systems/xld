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

type Ordered = {slot: Int, entry: object.Relocation}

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
pure thread_local_target(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, entry: object.Relocation) -> Result[Int, failure.LinkError] {
  let site = symbols.definition(resolution, object_index, entry.symbol)?
  if site == null { return Ok(0) }
  arrange.symbol_address(resolution, layout, site)
}

# Whether a reference names a weak symbol that no definition or import reaches: its address is zero.
pure unresolved_weak(resolution: plan.Resolution, object_index: Int, symbol_index: Int) -> Bool {
  let unit = resolution.objects[object_index]
  if symbol_index < unit.first_global or symbol_index >= unit.symbols.len() { return false }
  let symbol = unit.symbols[symbol_index]
  if !(symbol.place is object.Undefined) or symbol.bind != abi.STB_WEAK { return false }
  let name = symnames.symbol_key(symbol)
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
pure operand(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, entry: object.Relocation) -> Result[Int, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let meaning = got.reference(unit.machine, entry.kind)
  if meaning is relocation.GotBase { return got.base(resolution, layout) }
  if meaning is relocation.TpOffset or meaning is relocation.DtpOffset {
    let site = symbols.definition(resolution, object_index, entry.symbol)?
    let dynamic = resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.Exec
    if site == null {
      if dynamic or resolution.allow_undefined { return Ok(0) }
      return Err(failure.unsupported(f"{unit.name}: thread-local reference to undefined weak symbol {unit.symbols[entry.symbol].name}"))
    }
    let target = arrange.symbol_address(resolution, layout, site)?
    let thread_frame = frame(resolution, layout, object_index)?
    if meaning is relocation.TpOffset { return Ok(target - thread_frame.thread_pointer) }
    return Ok(target - thread_frame.block_start)
  }
  if meaning is relocation.Descriptor { return got.descriptor_address(resolution, layout, object_index, entry.symbol) }
  if meaning is relocation.ModuleSlot { return got.module_slot_address(resolution, layout, object_index, entry.symbol) }
  if meaning is relocation.TlsGd { return got.tlsgd_address(resolution, layout, object_index, entry.symbol) }
  var target = 0
  var through_plt = false
  if call_through_plt(unit.machine, entry.kind) and entry.symbol >= unit.first_global {
    let name = unit.symbols[entry.symbol].name
    if let Ok(plt_site) = resolution.plt.get(name) {
      target = arrange.symbol_address(resolution, layout, plt_site)?
      through_plt = true
    }
  }
  if !through_plt {
    let site = symbols.definition(resolution, object_index, entry.symbol)?
    if meaning is relocation.Slot { return got.slot_address(resolution, layout, object_index, entry.symbol) }
    if meaning is relocation.SlotOffset {
      let slot = got.slot_address(resolution, layout, object_index, entry.symbol)?
      return Ok(slot - got.base(resolution, layout)?)
    }
    if meaning is relocation.TpSlot { return got.tp_slot_address(resolution, layout, object_index, entry.symbol) }
    if meaning is relocation.SymbolSize {
      if site == null { return Ok(0) }
      let chosen = site ?? plan.Site(object: 0, symbol: 0)
      return Ok(resolution.objects[chosen.object].symbols[chosen.symbol].size)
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
  let target = if sequence.uses_symbol(unit.machine, entry.kind) { thread_local_target(resolution, layout, object_index, entry)? } else { 0 }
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

pure linktime_site(resolution: plan.Resolution, object_index: Int, entry: object.Relocation) -> Result[plan.Site?, failure.LinkError] {
  let site = symbols.definition(resolution, object_index, entry.symbol)?
  if site == null { return Ok(null) }
  let chosen = site ?? plan.Site(object: 0, symbol: 0)
  let unit = resolution.objects[chosen.object]
  let symbol = unit.symbols[chosen.symbol]
  if symbol.kind == STT_GNU_IFUNC { return Ok(null) }
  if symbol.place is object.Absolute and (resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.StaticPie) { return Ok(null) }
  if resolution.output_kind == request.Shared {
    let visible = symbol.visibility == 0 or symbol.visibility == 3
    if (symbol.bind == abi.STB_GLOBAL or symbol.bind == abi.STB_WEAK) and visible { return Ok(null) }
  }
  if unit.name == "<linker>" {
    match symbol.place {
      object.InSection(section) => {
        let name = unit.sections[section].name
        if name == ".plt" or name == ".copyrel" or name == ".copyrel.rel.ro" { return Ok(null) }
      }
      else => ()
    }
  }
  Ok(site)
}

pure got_relaxation(resolution: plan.Resolution, layout: plan.Layout, object_index: Int, section_index: Int, ordered: List[object.Relocation], position: Int) -> Result[RelaxPatch?, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let section = unit.sections[section_index]
  let entry = ordered[position]
  let loaded = layout.addresses[object_index][section_index]
  if loaded == null { return Ok(null) }
  let base = loaded ?? 0
  match unit.machine {
    request.Amd64 => {
      let kind = entry.kind
      if kind != 41 and kind != 42 and kind != 43 { return Ok(null) }
      if entry.offset < 3 { return Ok(null) }
      guard let site = linktime_site(resolution, object_index, entry)? else { return Ok(null) }
      let target = arrange.symbol_address(resolution, layout, site)?
      let context = section.data.slice(entry.offset - 3, length: 3)
      let prefix = amd64.relax_got_prefix(kind, context)
      if prefix == null { return Ok(null) }
      match encoded(request.Amd64, AMD64_PC32, b"\0\0\0\0", relocation.Operands(symbol: target, addend: entry.addend, place: base + entry.offset)) {
        Ok(disp) => {
          let length = amd64.relax_got_prefix_len(kind)
          Ok(RelaxPatch(start: entry.offset - length, contents: bytes.concat([prefix ?? b"", disp]), absorbed: 0))
        }
        Err(_) => Ok(null)
      }
    }
    request.Arm64 => {
      if !resolution.relax { return Ok(null) }
      if entry.kind != ARM64_ADR_GOT_PAGE and entry.kind != ARM64_ADR_PREL_PG_HI21 { return Ok(null) }
      if position + 1 >= ordered.len() { return Ok(null) }
      let next = ordered[position + 1]
      let paired_kind = if entry.kind == ARM64_ADR_GOT_PAGE { ARM64_LD64_GOT_LO12_NC } else { ARM64_ADD_ABS_LO12_NC }
      if next.offset != entry.offset + 4 or next.kind != paired_kind or next.symbol != entry.symbol or next.addend != entry.addend { return Ok(null) }
      if entry.kind == ARM64_ADR_GOT_PAGE and entry.addend != 0 { return Ok(null) }
      if entry.offset + 8 > section.data.len() { return Ok(null) }
      guard let site = linktime_site(resolution, object_index, entry)? else { return Ok(null) }
      let target = arrange.symbol_address(resolution, layout, site)? + entry.addend
      let high = section.data.slice(entry.offset, length: 4)
      let low = section.data.slice(entry.offset + 4, length: 4)
      let patched = if entry.kind == ARM64_ADR_GOT_PAGE {
        arm64.relax_got_pair(high, low, target, base + entry.offset)
      } else {
        arm64.relax_address_pair(high, low, target, base + entry.offset)
      }
      match patched {
        Ok(replacement) => {
          if replacement == null { return Ok(null) }
          Ok(RelaxPatch(start: entry.offset, contents: replacement ?? b"", absorbed: 1))
        }
        Err(_) => Ok(null)
      }
    }
  }
}

pure rewrites_here(machine: request.Machine, output_kind: request.OutputKind, relax: Bool, data: Bytes, entry: object.Relocation) -> Bool {
  if !sequence.rewrites(machine, data, entry) { return false }
  let dynamic = output_kind is request.Pie or output_kind is request.Shared or output_kind is request.Exec
  if !dynamic { return true }
  entry.kind == AMD64_TLSLD and got.relaxes_tlsld(machine, output_kind, relax)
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
  let machine = unit.machine
  let is_amd64 = machine is request.Amd64
  let relax = resolution.relax
  let output_kind = resolution.output_kind
  let dynamic = output_kind is request.Pie or output_kind is request.Shared or output_kind is request.Exec
  let debug_section = tombstone.in_debug(section.name)
  var out = section.data
  var cursor = 0
  let ordered = if ordered_by_offset(entries) { entries } else { entries |> sort-by .offset }
  var max_kind = 0
  for entry in ordered { if entry.kind > max_kind { max_kind = entry.kind } }
  # Per-kind results cached across the section's relocations: -1 unknown, -2 unsupported width.
  var widths = [-1 for _ in range(max_kind + 1)]
  var classes = [-1 for _ in range(max_kind + 1)]
  var position = 0
  while position < ordered.len() {
    let entry = ordered[position]
    let kind = entry.kind
    let got_candidate = (is_amd64 and (kind == 41 or kind == 42 or kind == 43)) or (!is_amd64 and relax and (kind == 311 or kind == 275))
    let relaxed_got = if got_candidate { got_relaxation(resolution, layout, object_index, section_index, ordered, position)? } else { null }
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
    if tls_kind and sequence.rewrites(machine, section.data, entry) {
      if !dynamic {
        sequence_rewrite = true
      } else {
        if output_kind is request.Exec {
          match linktime_site(resolution, object_index, entry) {
            Ok(site) => if site != null { sequence_rewrite = true }
            Err(_) => ()
          }
        }
        if !sequence_rewrite and kind == 20 and got.relaxes_tlsld(machine, output_kind, relax) { sequence_rewrite = true }
      }
    }
    if sequence_rewrite {
      let patch = rewritten(resolution, layout, object_index, section_index, ordered, position)?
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
    if entry.offset < cursor { return Err(failure.unsupported(f"{unit.name}: overlapping relocations in {section.name}")) }
    if entry.offset + width > section.data.len() { return Err(failure.malformed(unit.name, f"a relocation in {section.name} lies outside it")) }
    var target = 0
    var addend = entry.addend
    if loaded != null {
      target = operand(resolution, layout, object_index, entry)?
    } else {
      let symbol = unit.symbols[entry.symbol]
      let dead_target = entry.symbol == 0 or (entry.symbol >= unit.first_global and symbol.discarded_from != null)
      if dead_target {
        if debug_section {
          let mark = tombstone.value(machine, kind, section.name)
          if mark != null {
            target = mark
            addend = 0
          }
        }
      } else {
        let site = symbols.definition(resolution, object_index, entry.symbol)?
        var dead_site = false
        if site != null and debug_section {
          let chosen = site ?? plan.Site(object: 0, symbol: 0)
          let place = resolution.objects[chosen.object].symbols[chosen.symbol].place
          match place {
            object.InSection(target) => { dead_site = layout.addresses[chosen.object][target] == null and layout.positions[chosen.object][target] == null }
            object.InObject(owner, target) => { dead_site = layout.addresses[owner][target] == null and layout.positions[owner][target] == null }
            else => ()
          }
        }
        if dead_site {
          # Other relocation kinds take S as 0, as the donor does.
          let mark = tombstone.value(machine, kind, section.name)
          if mark != null {
            target = mark
            addend = 0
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
            target = resolution.objects[chosen.object].symbols[chosen.symbol].size
          } else if kind_class == 2 {
            # A thread-local offset in debugging information is relative to the thread pointer or the block, as in code.
            target = operand(resolution, layout, object_index, entry)?
          } else {
            target = arrange.symbol_in_file(resolution, layout, site)?
          }
        }
      }
    }
    let before = section.data.slice(entry.offset, length: width)
    let operands = relocation.Operands(symbol: target, addend: addend, place: base + entry.offset, weak_undefined: unresolved_weak(resolution, object_index, entry.symbol))
    let result = if loaded != null { with_thunk(layout, machine, kind, before, operands) } else if is_amd64 { amd64.encode(kind, before, operands) } else { arm64.encode(kind, before, operands) }
    match result {
      Ok(field) => { out = bytes.with_bytes(out, entry.offset, field) ?? out }
      Err(problem) => {
        let name = unit.symbols[entry.symbol].name
        let detail = match problem {
          relocation.EncodeError.OutOfRange {..} => f"relocation {relocation_name(machine, kind)} against {name} out of range: {problem.message}"
          else => f"relocation type {kind} against {name}: {problem.message}"
        }
        return Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: entry.offset, message: f"{unit.name}:({section.name}): {detail}"))
      }
    }
    cursor = entry.offset + width
  }
  Ok(out)
}

pure ordered_by_offset(entries: List[object.Relocation]) -> Bool {
  var previous = -1
  for entry in entries {
    if entry.offset < previous { return false }
    previous = entry.offset
  }
  true
}

pure might_relax(machine: request.Machine, relax: Bool, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind == 41 or kind == 42 or kind == 43
    request.Arm64 => relax and (kind == ARM64_ADR_GOT_PAGE or kind == ARM64_ADR_PREL_PG_HI21)
  }
}

pure relaxable_sequence(resolution: plan.Resolution, object_index: Int, section: object.Section, entry: object.Relocation) -> Bool {
  if !sequence.rewrites(resolution.objects[object_index].machine, section.data, entry) { return false }
  if !(resolution.output_kind is request.Pie or resolution.output_kind is request.Shared or resolution.output_kind is request.Exec) { return true }
  if resolution.output_kind is request.Exec {
    match linktime_site(resolution, object_index, entry) {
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
  let entries = unit.relocations[section_index]
  var kinds = [entry.kind for entry in entries]
  var ordered: List[Ordered] = []
  for slot, entry in entries { ordered += [Ordered(slot: slot, entry: entry)] }
  let sorted = if ordered_by_offset(entries) { ordered } else { ordered |> sort-by { |item| item.entry.offset } }
  let mapped = [item.entry for item in sorted]
  var position = 0
  while position < sorted.len() {
    let entry = sorted[position].entry
    if let origin = entry.source {
      kinds[sorted[position].slot] = origin.kind
      position += 1
      continue
    }
    if relaxable_sequence(resolution, object_index, section, entry) or rewrites_here(unit.machine, resolution.output_kind, resolution.relax, section.data, entry) {
      let patch = rewritten(resolution, layout, object_index, section_index, mapped, position)?
      let replacements = sequence.emitted_kinds(unit.machine, mapped, position, patch.absorbed)
      if position + 1 + patch.absorbed > sorted.len() { return Err(failure.malformed(unit.name, f"a relocation sequence in {section.name} lies outside the section")) }
      for offset, kind in replacements { kinds[sorted[position + offset].slot] = kind }
      position += 1 + patch.absorbed
      continue
    }
    let relaxed_got = if might_relax(unit.machine, resolution.relax, entry.kind) { got_relaxation(resolution, layout, object_index, section_index, mapped, position)? } else { null }
    if relaxed_got != null {
      let patch = relaxed_got ?? RelaxPatch(start: 0, contents: b"", absorbed: 0)
      if position + 1 + patch.absorbed > sorted.len() { return Err(failure.malformed(unit.name, f"a relaxation in {section.name} lies outside the section")) }
      if unit.machine == request.Amd64 {
        kinds[sorted[position].slot] = AMD64_PC32
      } else if entry.kind == ARM64_ADR_GOT_PAGE {
        kinds[sorted[position].slot] = ARM64_ADR_PREL_PG_HI21
        kinds[sorted[position + 1].slot] = ARM64_ADD_ABS_LO12_NC
      } else {
        kinds[sorted[position].slot] = ARM64_NONE
        kinds[sorted[position + 1].slot] = ARM64_ADR_PREL_LO21
      }
      position += 1 + patch.absorbed
      continue
    }
    position += 1
  }
  Ok(kinds)
}
