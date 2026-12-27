##! Replaces landing-pad instructions in functions whose address is never taken with NOPs.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request

const R_X86_64_PLT32 = 4
const R_X86_64_PLTOFF64 = 31
const R_AARCH64_JUMP26 = 282
const R_AARCH64_CALL26 = 283
const VISIBILITY_PROTECTED = 3

type Patch = {offset: Int, bytes: Bytes}

type Dest = {owner: Int, section: Int, offset: Int}

# The output file offset of the start of a loaded input section.
pure section_offset(layout: plan.Layout, owner: Int, section: Int) -> Int? {
  for chunk in layout.chunks {
    for piece in chunk.pieces {
      if piece.object == owner and piece.section == section { return chunk.offset + piece.offset }
    }
  }
  null
}

pure landing(machine: request.Machine) -> Bytes {
  match machine {
    request.Amd64 => b"\xf3\x0f\x1e\xfa"
    request.Arm64 => b"\x5f\x24\x03\xd5"
  }
}

pure replacement(machine: request.Machine) -> Bytes {
  match machine {
    request.Amd64 => b"\x0f\x1f\x40\x00"
    request.Arm64 => b"\x1f\x20\x03\xd5"
  }
}

pure call_kind(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind == R_X86_64_PLT32 or kind == R_X86_64_PLTOFF64
    request.Arm64 => kind == R_AARCH64_JUMP26 or kind == R_AARCH64_CALL26
  }
}

# The input section and offset a relocation names.
pure destination(resolution: plan.Resolution, object_index: Int, symbol_index: Int, addend: Int) -> Dest? {
  let unit = resolution.objects[object_index]
  let table = unit.symbols
  if symbol_index < 0 or symbol_index >= object.symbol_count(table) { return null }
  let kind = object.symbol_kind(table, symbol_index)
  if kind == abi.STT_SECTION {
    let tag = object.symbol_place_tag(table, symbol_index)
    if tag == object.PLACE_IN_SECTION {
      return Dest(owner: object_index, section: table.sections[symbol_index], offset: addend)
    }
    return null
  }
  var owner = object_index
  var target_table = table
  var target_index = symbol_index
  if symbol_index >= unit.first_global {
    match resolution.sites.get(table.names[symbol_index]) {
      Ok(site) => {
        owner = site.object
        target_table = resolution.objects[owner].symbols
        target_index = site.symbol
      }
      Err(_) => return null
    }
  }
  let value = target_table.values[target_index]
  let tag = object.symbol_place_tag(target_table, target_index)
  if tag == object.PLACE_IN_SECTION { return Dest(owner: owner, section: target_table.sections[target_index], offset: value) }
  if tag == object.PLACE_IN_OBJECT {
    let other = target_table.sections[target_index]
    let subsections = target_table.subsections
    let section_index = if subsections != null { subsections[target_index] } else { -1 }
    return Dest(owner: other, section: section_index, offset: value)
  }
  null
}

# Whether an input section's contents at offset hold a landing pad.
pure has_pad(resolution: plan.Resolution, dest: Dest, machine: request.Machine) -> Bool {
  if dest.owner < 0 or dest.owner >= resolution.objects.len() { return false }
  let unit = resolution.objects[dest.owner]
  if dest.section <= 0 or dest.section >= unit.sections.len() { return false }
  let section = unit.sections[dest.section]
  if section.flags.word_and(abi.SHF_ALLOC) == 0 or section.flags.word_and(abi.SHF_EXECINSTR) == 0 { return false }
  if dest.offset < 0 or dest.offset + 4 > section.data.len() { return false }
  section.data.slice(dest.offset, length: 4) == landing(machine)
}

pure restore_key(dest: Dest) -> Str { f"{dest.owner}:{dest.section}:{dest.offset}" }

pure add_restore(keys: Map[Bool], resolution: plan.Resolution, dest: Dest?, machine: request.Machine) -> Map[Bool] {
  if dest == null { return keys }
  let target = dest ?? Dest(owner: 0, section: 0, offset: 0)
  if !has_pad(resolution, target, machine) { return keys }
  var next = keys
  next[restore_key(target)] = true
  next
}

## Rewrites the landing pads of address-untaken functions in image.
export pure rewrite(resolution: plan.Resolution, layout: plan.Layout, machine: request.Machine, wanted: request.Request, image: Bytes) -> Result[Bytes, failure.LinkError] {
  var restore: Map[Bool] = {}
  for object_index, unit in resolution.objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let relocations = unit.relocations[section_index]
      let entry_kinds = relocations.kinds
      let entry_symbols = relocations.symbols
      let entry_addends = relocations.addends
      for entry_index in range(object.relocation_count(relocations)) {
        if call_kind(machine, entry_kinds[entry_index]) { continue }
        let dest = destination(resolution, object_index, entry_symbols[entry_index], entry_addends[entry_index])
        restore = add_restore(restore, resolution, dest, machine)
      }
    }
  }
  match resolution.sites.get(wanted.entry) {
    Ok(site) => { restore = add_restore(restore, resolution, destination(resolution, site.object, site.symbol, 0), machine) }
    Err(_) => ()
  }
  for name in ["_init", "_fini"] {
    match resolution.sites.get(name) {
      Ok(site) => { restore = add_restore(restore, resolution, destination(resolution, site.object, site.symbol, 0), machine) }
      Err(_) => ()
    }
  }
  let exported = wanted.output_kind == request.Shared or (wanted.output_kind == request.Pie and wanted.export_dynamic)
  if exported {
    for object_index, unit in resolution.objects {
      if unit.name == "<linker>" { continue }
      let table = unit.symbols
      for index in range(unit.first_global, object.symbol_count(table)) {
        let visibility = object.symbol_visibility(table, index)
        let visible = visibility == 0 or visibility == VISIBILITY_PROTECTED
        if !visible or object.symbol_kind(table, index) != abi.STT_FUNC { continue }
        if object.symbol_undefined(table, index) or object.symbol_absolute(table, index) { continue }
        restore = add_restore(restore, resolution, destination(resolution, object_index, index, 0), machine)
      }
    }
  }
  for thunk in layout.thunks {
    for object_index, unit in resolution.objects {
      if unit.name == "<linker>" { continue }
      for section_index, section in unit.sections {
        if section.flags.word_and(abi.SHF_ALLOC) == 0 or section.flags.word_and(abi.SHF_EXECINSTR) == 0 { continue }
        let base = layout.addresses[object_index][section_index]
        if base == null { continue }
        let symbol_table = unit.symbols
        for symbol_index in range(object.symbol_count(symbol_table)) {
          if object.symbol_kind(symbol_table, symbol_index) != abi.STT_FUNC { continue }
          let home = object.symbol_in_section(symbol_table, symbol_index)
          if home != null and (home ?? 0) == section_index and (base ?? 0) + symbol_table.values[symbol_index] == thunk.target {
            restore = add_restore(restore, resolution, Dest(owner: object_index, section: section_index, offset: symbol_table.values[symbol_index]), machine)
          }
        }
      }
    }
  }

  var patches: List[Patch] = []
  var seen: Map[Bool] = {}
  let pad = landing(machine)
  let nop = replacement(machine)
  for object_index, unit in resolution.objects {
    if unit.name == "<linker>" { continue }
    let table = unit.symbols
    for symbol_index in range(unit.first_global, object.symbol_count(table)) {
      if object.symbol_kind(table, symbol_index) != abi.STT_FUNC { continue }
      let found_section = object.symbol_in_section(table, symbol_index)
      if found_section == null { continue }
      let section_index = found_section ?? 0
      if section_index <= 0 or section_index >= unit.sections.len() { continue }
      let section = unit.sections[section_index]
      if section.flags.word_and(abi.SHF_ALLOC) == 0 or section.flags.word_and(abi.SHF_EXECINSTR) == 0 { continue }
      let value = table.values[symbol_index]
      if value < 0 or value + 4 > section.data.len() { continue }
      if section.data.slice(value, length: 4) != pad { continue }
      let dest = Dest(owner: object_index, section: section_index, offset: value)
      if restore_key(dest) in restore { continue }
      let base = section_offset(layout, object_index, section_index)
      if base == null { continue }
      let offset = (base ?? 0) + value
      let key = f"{offset}"
      if key in seen { continue }
      seen[key] = true
      patches += [Patch(offset: offset, bytes: nop)]
    }
  }
  var sorted = patches |> sort-by .offset
  var parts: List[Bytes] = []
  var cursor = 0
  for patch in sorted {
    if patch.offset < cursor or patch.offset + 4 > image.len() {
      return Err(failure.malformed("<linker>", "an endbr patch lies outside the output"))
    }
    if patch.offset > cursor { parts += [image.slice(cursor, length: patch.offset - cursor)] }
    parts += [patch.bytes]
    cursor = patch.offset + 4
  }
  if cursor < image.len() { parts += [image.slice(cursor)] }
  Ok(bytes.concat(parts))
}
