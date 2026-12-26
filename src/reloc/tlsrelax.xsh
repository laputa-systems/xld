##! Relaxes thread-local access sequences of a dynamic output in place when the target's offset from the thread
##! pointer is known at link time (local-exec) or at process startup (initial-exec).

use src.contracts.object
use src.contracts.plan
use src.contracts.request

const ARM64_NONE = 0
const ARM64_TLSDESC_ADR_PAGE21 = 562
const ARM64_TLSDESC_LD64_LO12 = 563
const ARM64_TLSDESC_ADD_LO12 = 564
const ARM64_TLSDESC_CALL = 569
const ARM64_TLSLE_MOVW_TPREL_G1 = 545
const ARM64_TLSLE_MOVW_TPREL_G0_NC = 548
const ARM64_TLSIE_ADR_GOTTPREL_PAGE21 = 541
const ARM64_TLSIE_LD64_GOTTPREL_LO12_NC = 542

const AMD64_PC32 = 2
const AMD64_PLT32 = 4
const AMD64_GOTPCREL = 9
const AMD64_TLSGD = 19
const AMD64_TLSLD = 20
const AMD64_GOTPCRELX = 41
const AMD64_PLTOFF64 = 31
const AMD64_GOTPC32_TLSDESC = 34
const AMD64_TLSDESC_CALL = 35
const AMD64_TPOFF32 = 23
const AMD64_GOTTPOFF = 22
const AMD64_NONE = 0
const AMD64_LEA = 141
const AMD64_MOV_LOAD = 139
const AMD64_REX_W = 72
const AMD64_REX_WR = 76
const AMD64_REX_WB = 73
const AMD64_REGISTER_DIRECT = 192
const AMD64_MOV_IMMEDIATE = 199
const AMD64_RIP_RELATIVE = 5
const AMD64_MODRM_RM_AND_MODE = 199

const ARM64_NOP = 3573751839
const ARM64_MOVZ_X0_LSL16 = 3533701120
const ARM64_MOVK_X0 = 4068474880
const ARM64_ADRP_X0 = 2415919104
const ARM64_LDR_X0 = 4181721088

const SHF_ALLOC = 2
const SHT_NULL = 0

const MODE_LOCAL = 0
const MODE_INITIAL = 1
const MODE_KEEP = 2

type Edit = {offset: Int, data: Bytes}

type Changes = {data: Bytes?, entries: List[object.Relocation]}

pure raw(values: List[Int]) -> Bytes {
  bytes.from_ints(values) ?? b""
}

pure word4(value: Int) -> Bytes {
  bytes.pack_le(value, 4) ?? b""
}

pure at(data: Bytes, index: Int) -> Int {
  if index < 0 { return -1 }
  data.byte_at(index) ?? -1
}

pure has(data: Bytes, start: Int, expected: List[Int]) -> Bool {
  for position, value in expected {
    if at(data, start + position) != value { return false }
  }
  true
}

pure imported(unit: object.Object, index: Int, sites: Map[plan.Site], imports: Map[Bool]) -> Bool {
  if index < unit.first_global { return false }
  let name = unit.symbols.names[index]
  if name in sites { return false }
  name in imports
}

pure mode_of(unit: object.Object, symbol_index: Int, sites: Map[plan.Site], imports: Map[Bool], kind: request.OutputKind, z_dlopen: Bool) -> Int {
  if kind != request.Shared and !imported(unit, symbol_index, sites, imports) { return MODE_LOCAL }
  if kind == request.Shared and z_dlopen { return MODE_KEEP }
  MODE_INITIAL
}

pure ordered_indices(entries: List[object.Relocation]) -> List[Int] {
  var indices: List[Int] = []
  for index in range(entries.len()) { indices += [index] }
  indices |> sort-by { |index| entries[index].offset }
}

pure rebuild(data: Bytes, edits: List[Edit]) -> Bytes {
  var parts: List[Bytes] = []
  var cursor = 0
  for edit in edits |> sort-by .offset {
    if edit.offset < cursor { continue }
    parts += [data.slice(cursor, length: edit.offset - cursor), edit.data]
    cursor = edit.offset + edit.data.len()
  }
  parts += [data.slice(cursor)]
  bytes.concat(parts)
}

pure arm64_changes(section: object.Section, entries: List[object.Relocation], unit: object.Object, sites: Map[plan.Site], imports: Map[Bool], kind: request.OutputKind, z_dlopen: Bool) -> Changes {
  let ordered = ordered_indices(entries)
  var updated = entries
  var edits: List[Edit] = []
  var position = 0
  while position < ordered.len() {
    let first = ordered[position]
    let entry = entries[first]
    if entry.kind == ARM64_TLSDESC_ADR_PAGE21 and position + 3 < ordered.len() {
      let second = ordered[position + 1]
      let third = ordered[position + 2]
      let fourth = ordered[position + 3]
      let a = entries[second]
      let b = entries[third]
      let c = entries[fourth]
      let sequence = a.kind == ARM64_TLSDESC_LD64_LO12 and b.kind == ARM64_TLSDESC_ADD_LO12 and c.kind == ARM64_TLSDESC_CALL
      let offsets = a.offset == entry.offset + 4 and b.offset == entry.offset + 8 and c.offset == entry.offset + 12
      let same = a.symbol == entry.symbol and b.symbol == entry.symbol and c.symbol == entry.symbol
      if sequence and offsets and same {
        let mode = mode_of(unit, entry.symbol, sites, imports, kind, z_dlopen)
        if mode == MODE_LOCAL {
          updated[first] = {...entry, kind: ARM64_NONE}
          updated[second] = {...a, kind: ARM64_NONE}
          updated[third] = {...b, kind: ARM64_TLSLE_MOVW_TPREL_G1}
          updated[fourth] = {...c, kind: ARM64_TLSLE_MOVW_TPREL_G0_NC}
          let bytes = bytes.concat([word4(ARM64_NOP), word4(ARM64_NOP), word4(ARM64_MOVZ_X0_LSL16), word4(ARM64_MOVK_X0)])
          edits += [Edit(offset: entry.offset, data: bytes)]
          position += 4
          continue
        }
        if mode == MODE_INITIAL {
          updated[first] = {...entry, kind: ARM64_NONE}
          updated[second] = {...a, kind: ARM64_NONE}
          updated[third] = {...b, kind: ARM64_TLSIE_ADR_GOTTPREL_PAGE21}
          updated[fourth] = {...c, kind: ARM64_TLSIE_LD64_GOTTPREL_LO12_NC}
          let bytes = bytes.concat([word4(ARM64_NOP), word4(ARM64_NOP), word4(ARM64_ADRP_X0), word4(ARM64_LDR_X0)])
          edits += [Edit(offset: entry.offset, data: bytes)]
          position += 4
          continue
        }
        position += 4
        continue
      }
    }
    position += 1
  }
  if edits.is_empty() { return Changes(data: null, entries: entries) }
  Changes(data: rebuild(section.data, edits), entries: updated)
}

type RipMove = {rex_imm: Int, modrm_imm: Int}

pure rip_move_at(data: Bytes, start: Int, opcode: Int) -> RipMove? {
  let rex = at(data, start)
  let actual = at(data, start + 1)
  let modrm = at(data, start + 2)
  if actual != opcode or modrm < 0 or modrm.word_and(AMD64_MODRM_RM_AND_MODE) != AMD64_RIP_RELATIVE { return null }
  let register = modrm.word_shr(3).word_and(7)
  if rex == AMD64_REX_W { return RipMove(rex_imm: AMD64_REX_W, modrm_imm: AMD64_REGISTER_DIRECT + register) }
  if rex == AMD64_REX_WR { return RipMove(rex_imm: AMD64_REX_WB, modrm_imm: AMD64_REGISTER_DIRECT + register) }
  null
}

pure origin(entry: object.Relocation) -> object.SourceRelocation {
  object.SourceRelocation(offset: entry.offset, kind: entry.kind, symbol: entry.symbol, addend: entry.addend)
}

pure amd64_changes(section: object.Section, entries: List[object.Relocation], unit: object.Object, sites: Map[plan.Site], imports: Map[Bool], kind: request.OutputKind, z_dlopen: Bool) -> Changes {
  let ordered = ordered_indices(entries)
  var updated = entries
  var edits: List[Edit] = []
  var position = 0
  while position < ordered.len() {
    let first = ordered[position]
    let entry = entries[first]
    if entry.kind == AMD64_GOTPC32_TLSDESC and position + 1 < ordered.len() {
      let second = ordered[position + 1]
      let call = entries[second]
      let paired = call.kind == AMD64_TLSDESC_CALL and call.offset == entry.offset + 4 and call.symbol == entry.symbol
      if paired and has(section.data, call.offset, [255, 16]) {
        let lea = rip_move_at(section.data, entry.offset - 3, AMD64_LEA)
        if lea != null {
          let shape = lea ?? RipMove(rex_imm: 0, modrm_imm: 0)
          let mode = mode_of(unit, entry.symbol, sites, imports, kind, z_dlopen)
          if mode == MODE_LOCAL {
            updated[first] = {...entry, kind: AMD64_TPOFF32, addend: entry.addend + 4, source: origin(entry)}
            updated[second] = {...call, kind: AMD64_NONE, source: origin(call)}
            let prefix = raw([shape.rex_imm, AMD64_MOV_IMMEDIATE, shape.modrm_imm])
            edits += [Edit(offset: entry.offset - 3, data: prefix), Edit(offset: call.offset, data: raw([102, 144]))]
            position += 2
            continue
          }
          if mode == MODE_INITIAL {
            updated[first] = {...entry, kind: AMD64_GOTTPOFF, source: origin(entry)}
            updated[second] = {...call, kind: AMD64_NONE, source: origin(call)}
            edits += [Edit(offset: entry.offset - 2, data: raw([AMD64_MOV_LOAD])), Edit(offset: call.offset, data: raw([102, 144]))]
            position += 2
            continue
          }
          position += 2
          continue
        }
      }
    }
    if entry.kind == AMD64_GOTTPOFF {
      let move = rip_move_at(section.data, entry.offset - 3, AMD64_MOV_LOAD)
      if move != null and mode_of(unit, entry.symbol, sites, imports, kind, z_dlopen) == MODE_LOCAL {
        let shape = move ?? RipMove(rex_imm: 0, modrm_imm: 0)
        updated[first] = {...entry, kind: AMD64_TPOFF32, addend: entry.addend + 4, source: origin(entry)}
        edits += [Edit(offset: entry.offset - 3, data: raw([shape.rex_imm, AMD64_MOV_IMMEDIATE, shape.modrm_imm]))]
        position += 1
        continue
      }
      position += 1
      continue
    }
    if entry.kind == AMD64_TLSGD and position + 1 < ordered.len() {
      let second = ordered[position + 1]
      let call = entries[second]
      let mode = mode_of(unit, entry.symbol, sites, imports, kind, z_dlopen)
      if mode != MODE_KEEP {
        let paired_offset = call.offset == entry.offset + 8
        let direct = paired_offset and (call.kind == AMD64_PLT32 or call.kind == AMD64_PC32)
        let through_table = paired_offset and (call.kind == AMD64_GOTPCREL or call.kind == AMD64_GOTPCRELX)
        let call_shape = if direct { has(section.data, entry.offset + 4, [102, 102, 72, 232]) } else { through_table and has(section.data, entry.offset + 4, [102, 72, 255, 21]) }
        let standard_start = entry.offset - 4
        let standard_fits = standard_start >= 0 and standard_start + 16 <= section.data.len()
        if standard_fits and (direct or through_table) and call_shape and has(section.data, standard_start, [102, 72, 141, 61]) {
          let contents = if mode == MODE_LOCAL { raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192, 0, 0, 0, 0]) } else { raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 3, 5, 0, 0, 0, 0]) }
          updated[first] = {...entry, kind: AMD64_NONE, source: origin(entry)}
          if mode == MODE_LOCAL {
            updated[second] = {...call, kind: AMD64_TPOFF32, symbol: entry.symbol, addend: 0, source: origin(call)}
          } else {
            updated[second] = {...call, kind: AMD64_GOTTPOFF, symbol: entry.symbol, addend: entry.addend, source: origin(call)}
          }
          edits += [Edit(offset: standard_start, data: contents)]
          position += 2
          continue
        }
        let large_start = entry.offset - 3
        let large_fits = large_start >= 0 and large_start + 22 <= section.data.len()
        let large_paired = call.offset == entry.offset + 6 and call.kind == AMD64_PLTOFF64
        if large_fits and large_paired and has(section.data, large_start, [72, 141, 61]) and has(section.data, entry.offset + 4, [72, 184]) {
          let contents = if mode == MODE_LOCAL { raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192, 0, 0, 0, 0, 102, 15, 31, 68, 0, 0]) } else { raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 3, 5, 0, 0, 0, 0, 102, 15, 31, 68, 0, 0]) }
          updated[first] = {...entry, kind: AMD64_NONE, source: origin(entry)}
          if mode == MODE_LOCAL {
            updated[second] = {...call, offset: entry.offset + 9, kind: AMD64_TPOFF32, symbol: entry.symbol, addend: 0, source: origin(call)}
          } else {
            updated[second] = {...call, offset: entry.offset + 9, kind: AMD64_GOTTPOFF, symbol: entry.symbol, addend: entry.addend, source: origin(call)}
          }
          edits += [Edit(offset: large_start, data: contents)]
          position += 2
          continue
        }
      }
      position += 1
      continue
    }
    position += 1
  }
  if edits.is_empty() { return Changes(data: null, entries: entries) }
  Changes(data: rebuild(section.data, edits), entries: updated)
}

## The objects with every relaxable thread-local access sequence rewritten for a dynamic output.
export pure relax(objects: List[object.Object], sites: Map[plan.Site], imports: Map[Bool], machine: request.Machine, kind: request.OutputKind, relax_enabled: Bool, z_dlopen: Bool) -> List[object.Object] {
  if !relax_enabled { return objects }
  let dynamic_kind = kind is request.Pie or kind is request.Shared or (machine == request.Amd64 and kind is request.Exec)
  if !dynamic_kind { return objects }
  var result: List[object.Object] = []
  for unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    for section_index, section in unit.sections {
      if section.kind == SHT_NULL or section.flags.word_and(SHF_ALLOC) == 0 { continue }
      let table = relocations[section_index]
      if object.relocation_count(table) == 0 { continue }
      let entries = object.relocations_of(table)
      let changes = match machine {
        request.Amd64 => amd64_changes(section, entries, unit, sites, imports, kind, z_dlopen)
        request.Arm64 => arm64_changes(section, entries, unit, sites, imports, kind, z_dlopen)
      }
      if changes.data != null {
        sections[section_index] = {...section, data: changes.data ?? b""}
        relocations[section_index] = object.columns_of_relocations(changes.entries)
      }
    }
    result += [{...unit, sections: sections, relocations: relocations}]
  }
  result
}
