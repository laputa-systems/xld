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
  if symbol_index < 0 or symbol_index >= unit.symbols.len() { return null }
  let symbol = unit.symbols[symbol_index]
  if symbol.kind == abi.STT_SECTION {
    match symbol.place {
      object.InSection(section) => return Dest(owner: object_index, section: section, offset: addend)
      else => return null
    }
  }
  var owner = object_index
  var found = symbol
  if symbol_index >= unit.first_global {
    match resolution.sites.get(symbol.name) {
      Ok(site) => {
        owner = site.object
        found = resolution.objects[owner].symbols[site.symbol]
      }
      Err(_) => return null
    }
  }
  match found.place {
    object.InSection(section) => Dest(owner: owner, section: section, offset: found.value)
    object.InObject(other, section) => Dest(owner: other, section: section, offset: found.value)
    else => null
  }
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
      for entry in unit.relocations[section_index] {
        if call_kind(machine, entry.kind) { continue }
        let dest = destination(resolution, object_index, entry.symbol, entry.addend)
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
      for index in range(unit.first_global, unit.symbols.len()) {
        let symbol = unit.symbols[index]
        let visible = symbol.visibility == 0 or symbol.visibility == VISIBILITY_PROTECTED
        if !visible or symbol.kind != abi.STT_FUNC { continue }
        if symbol.place is object.Undefined or symbol.place is object.Absolute { continue }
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
        for symbol in unit.symbols {
          if symbol.kind != abi.STT_FUNC { continue }
          match symbol.place {
            object.InSection(home) => {
              if home == section_index and (base ?? 0) + symbol.value == thunk.target {
                restore = add_restore(restore, resolution, Dest(owner: object_index, section: section_index, offset: symbol.value), machine)
              }
            }
            else => ()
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
    for symbol_index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[symbol_index]
      if symbol.kind != abi.STT_FUNC { continue }
      match symbol.place {
        object.InSection(section_index) => {
          if section_index <= 0 or section_index >= unit.sections.len() { continue }
          let section = unit.sections[section_index]
          if section.flags.word_and(abi.SHF_ALLOC) == 0 or section.flags.word_and(abi.SHF_EXECINSTR) == 0 { continue }
          if symbol.value < 0 or symbol.value + 4 > section.data.len() { continue }
          if section.data.slice(symbol.value, length: 4) != pad { continue }
          let dest = Dest(owner: object_index, section: section_index, offset: symbol.value)
          if restore_key(dest) in restore { continue }
          let base = section_offset(layout, object_index, section_index)
          if base == null { continue }
          let offset = (base ?? 0) + symbol.value
          let key = f"{offset}"
          if key in seen { continue }
          seen[key] = true
          patches += [Patch(offset: offset, bytes: nop)]
        }
        else => ()
      }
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
