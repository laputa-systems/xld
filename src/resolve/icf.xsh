##! Identical code folding (--icf): merges identical loaded sections after garbage collection.
##!
##! Candidates are partitioned by contents, flags, relocations and the unwind records of each function. The partition
##! is refined until it stops splitting, with references to other candidates following their classes. A folded section
##! is discarded and its symbols move to the leader, which is the first in input order. FDEs of folded functions are
##! dropped from .eh_frame.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.merge
use src.linker.boundaries
use src.linker.dynamicout
use src.linker.ehframe
use src.linker.versioning
use src.report.paths
use src.resolve.symbols
use src.version.names as symnames

const SHT_LLVM_ADDRSIG = 1879002115
const EH_FRAME = ".eh_frame"
const GCC_EXCEPT_TABLE = ".gcc_except_table"
const R_X86_64_PLT32 = 4
const R_X86_64_PLTOFF64 = 31
const R_AARCH64_JUMP26 = 282
const R_AARCH64_CALL26 = 283

type Ref = {object: Int, section: Int}

type Tagged = {leader: Int, group: Group}

## One folded group: the leader kept, the member sections discarded into it, and the bytes saved.
export type Group = {leader: Str, members: List[Str], saved: Int}

## The objects after folding and the groups to report.
export type Folded = {objects: List[object.Object], groups: List[Group]}

type Target = {ref: Ref?, imported: Str?, identity: Str, value: Int, section_symbol: Bool}

type Visible = {exported: Map[Bool], preemptible: Map[Bool]}

type Reference = {edge: Int, text: Str}

type IndexedReloc = {index: Int, offset: Int, kind: Int, symbol: Int, addend: Int}

type RawFde = {object: Int, cie: Str, body: Str, relocations: List[IndexedReloc], drop_object: Int, drop_section: Int, drop_index: Int}

type BuiltKey = {fixed: Str, edges: List[Int]}

pure ref_key(r: Ref) -> Str {
  f"{r.object} {r.section}"
}

pure nothing_ref() -> Ref {
  Ref(object: -1, section: -1)
}

pure is_loaded(section: object.Section) -> Bool {
  section.kind != abi.SHT_NULL and section.flags.word_and(abi.SHF_ALLOC) != 0
}

pure is_exec(section: object.Section) -> Bool {
  section.flags.word_and(abi.SHF_EXECINSTR) != 0
}

pure is_gcc_except_table(name: Str) -> Bool {
  name == GCC_EXCEPT_TABLE or name.starts_with(".gcc_except_table.")
}

pure is_eligible(unit: object.Object, index: Int) -> Bool {
  let section = unit.sections[index]
  if section.kind == abi.SHT_NULL or !is_loaded(section) or section.size == 0 { return false }
  if section.kind == abi.SHT_NOBITS or section.name == EH_FRAME or boundaries.is_identifier(section.name) { return false }
  if merge.is_mergeable(unit, index) { return false }
  if is_exec(section) { return section.name != ".init" and section.name != ".fini" }
  let readonly = section.flags.word_and(abi.SHF_WRITE) == 0
  readonly or section.name.starts_with(".data.rel.ro") or is_gcc_except_table(section.name)
}

pure is_func_call(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind == R_X86_64_PLT32 or kind == R_X86_64_PLTOFF64
    request.Arm64 => kind == R_AARCH64_JUMP26 or kind == R_AARCH64_CALL26
  }
}

pure place_ref(object_index: Int, table: object.SymbolColumns, index: Int) -> Ref? {
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[index]
    return Ref(object: object_index, section: section)
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return Ref(object: owner, section: section)
  }
  null
}

pure null_place_identity(table: object.SymbolColumns, index: Int) -> Str {
  let name = table.names[index]
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_UNDEFINED { return f"undef {name}" }
  if tag == object.PLACE_COMMON { return f"common {name}" }
  if tag == object.PLACE_ABSOLUTE { return f"absolute {table.values[index]}" }
  if tag == object.PLACE_IN_SECTION { return f"section {table.sections[index]}" }
  if tag == object.PLACE_IN_OBJECT {
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return f"object {table.sections[index]} {section}"
  }
  if tag == object.PLACE_IMAGE_START { return "imagestart" }
  if tag == object.PLACE_IMAGE_END { return "imageend" }
  if tag == object.PLACE_TEXT_END { return "textend" }
  if tag == object.PLACE_DATA_END { return "dataend" }
  if tag == object.PLACE_BSS_START { return "bssstart" }
  if tag == object.PLACE_TLS_BLOCK_START { return "tlsblockstart" }
  let labels = table.labels
  let label = if labels != null { labels[index] } else { "" }
  if tag == object.PLACE_CHUNK_START { return f"chunkstart {label}" }
  if tag == object.PLACE_CHUNK_END { return f"chunkend {label}" }
  if tag == object.PLACE_CHUNK_SIZE { return f"chunksize {label}" }
  if tag == object.PLACE_ORDER_SYMBOL { return f"ordersymbol {label}" }
  if tag == object.PLACE_PHYS_CHUNK_START { return f"physchunkstart {label}" }
  if tag == object.PLACE_PHYS_CHUNK_END { return f"physchunkend {label}" }
  f"undef {name}"
}

pure visibility_of(objects: List[object.Object], resolution: plan.Resolution, wanted: request.Request, applied: versioning.Applied?) -> Visible {
  var exported: Map[Bool] = {}
  var preemptible: Map[Bool] = {}
  for object_index, unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      let name = symnames.symbol_key_at(table, index)
      guard let site = resolution.sites.get(name) else { continue }
      if site.object != object_index or site.symbol != index { continue }
      if dynamicout.exported_symbol_at(table, index, wanted.output_kind, applied, name) { exported[name] = true }
      if wanted.output_kind is request.Shared and dynamicout.preemptible_at(table, index, wanted, applied, name) {
        preemptible[name] = true
      }
    }
  }
  Visible(exported: exported, preemptible: preemptible)
}

pure target_of(objects: List[object.Object], resolution: plan.Resolution, visible: Visible, object_index: Int, index: Int) -> Target {
  let unit = objects[object_index]
  let table = unit.symbols
  if index <= 0 or index >= object.symbol_count(table) {
    return Target(ref: null, imported: null, identity: f"null {index}", value: 0, section_symbol: false)
  }
  let value = table.values[index]
  if index < unit.first_global {
    let found = place_ref(object_index, table, index)
    let identity = if found == null { null_place_identity(table, index) } else { "" }
    return Target(ref: found, imported: null, identity: identity, value: value, section_symbol: object.symbol_kind(table, index) == abi.STT_SECTION)
  }
  let name = symnames.symbol_key_at(table, index)
  match resolution.sites.get(name) {
    Ok(site) => {
      let definition_table = objects[site.object].symbols
      let found = place_ref(site.object, definition_table, site.symbol)
      let identity = if found == null { null_place_identity(definition_table, site.symbol) } else { "" }
      let imported = if visible.preemptible.get(name) ?? false { name } else { null }
      Target(ref: found, imported: imported, identity: identity, value: definition_table.values[site.symbol], section_symbol: object.symbol_kind(definition_table, site.symbol) == abi.STT_SECTION)
    }
    Err(_) => Target(ref: null, imported: name, identity: "", value: value, section_symbol: false)
  }
}

pure reference_of(objects: List[object.Object], target: Target, addend: Int, self_index: Int, index_of: Map[Int], uniques: List[Bool]) -> Reference {
  if let imported = target.imported {
    var edge = -1
    if let found = target.ref {
      let candidate = index_of.get(ref_key(found)) ?? -1
      if candidate >= 0 and (candidate == self_index or !uniques[candidate]) { edge = candidate }
    }
    return Reference(edge: edge, text: f"I {imported} v {target.value} a {addend}")
  }
  if let found = target.ref {
    let place = if target.section_symbol { target.value + addend } else { target.value }
    if let fragment = merge.fragment_at(objects[found.object], found.section, place) {
      let offset = if target.section_symbol { fragment.offset } else { fragment.offset + addend }
      return Reference(edge: -1, text: f"F {fragment.key} o {offset}")
    }
    let candidate = index_of.get(ref_key(found)) ?? -1
    if candidate >= 0 and (candidate == self_index or !uniques[candidate]) {
      return Reference(edge: candidate, text: f"v {target.value} a {addend}")
    }
    return Reference(edge: -1, text: f"S {found.object} {found.section} v {target.value} a {addend}")
  }
  Reference(edge: -1, text: f"X {target.identity} v {target.value} a {addend}")
}

pure mark(taken: Map[Bool], r: Ref?) -> Map[Bool] {
  if let found = r {
    var next = taken
    next[ref_key(found)] = true
    return next
  }
  taken
}

pure uleb_indices(data: Bytes) -> List[Int] {
  var values: List[Int] = []
  var at = 0
  while at < data.len() {
    var value = 0
    var scale = 1
    var more = true
    while at < data.len() and more {
      let byte = data.byte_at(at) ?? 0
      at += 1
      value += byte.word_and(127) * scale
      scale = scale * 128
      if byte.word_and(128) == 0 { more = false }
    }
    values += [value]
  }
  values
}

pure compute_taken(objects: List[object.Object], resolution: plan.Resolution, visible: Visible, wanted: request.Request) -> Map[Bool] {
  var taken: Map[Bool] = {}
  for name in [wanted.entry, wanted.init ?? "_init", wanted.fini ?? "_fini"] {
    if let Ok(site) = resolution.sites.get(name) {
      taken = mark(taken, place_ref(site.object, objects[site.object].symbols, site.symbol))
    }
  }
  for {key: name, value: _} in visible.exported {
    if let Ok(site) = resolution.sites.get(name) {
      taken = mark(taken, place_ref(site.object, objects[site.object].symbols, site.symbol))
    }
  }
  for object_index, unit in objects {
    var signature: object.Section? = null
    for section in unit.sections {
      if section.kind == SHT_LLVM_ADDRSIG and section.link != 0 { signature = section }
    }
    if let sig = signature {
      let symbol_count = object.symbol_count(unit.symbols)
      for index in uleb_indices(sig.data) {
        if index < 0 or index >= symbol_count { continue }
        let target = target_of(objects, resolution, visible, object_index, index)
        taken = mark(taken, target.ref)
      }
    } else {
      for section_index, section in unit.sections {
        if section.kind == abi.SHT_NULL or !is_loaded(section) or section.name == EH_FRAME { continue }
        let target_section = Ref(object: object_index, section: section_index)
        if !is_exec(section) { taken = mark(taken, target_section) }
        let relocations = unit.relocations[section_index]
        let entry_symbols = relocations.symbols
        let entry_kinds = relocations.kinds
        for entry_index in range(object.relocation_count(relocations)) {
          let target = target_of(objects, resolution, visible, object_index, entry_symbols[entry_index])
          if let found = target.ref {
            let dst = objects[found.object].sections[found.section]
            if !is_exec(dst) or !is_func_call(unit.machine, entry_kinds[entry_index]) {
              taken = mark(taken, found)
            }
          }
        }
      }
    }
  }
  taken
}

pure needs_unique(section: object.Section, taken: Bool, wanted: request.Request) -> Bool {
  if !taken { return false }
  if is_exec(section) { return wanted.icf != request.IcfAll }
  !wanted.ignore_data_address_equality and !is_gcc_except_table(section.name)
}

pure cie_symbol_key(object_index: Int, unit: object.Object, index: Int) -> Str {
  if index < 0 or index >= object.symbol_count(unit.symbols) { return f"bad {index}" }
  if index >= unit.first_global { f"g {unit.symbols.names[index]}" } else { f"l {object_index} {index}" }
}

pure trimmed(data: Bytes) -> Bytes {
  var end = data.len()
  while end > 0 and (data.byte_at(end - 1) ?? 1) == 0 { end -= 1 }
  data.slice(0, length: end)
}

pure collect_fdes(objects: List[object.Object], resolution: plan.Resolution, visible: Visible) -> Result[Map[List[RawFde]], failure.LinkError] {
  var by_ref: Map[List[RawFde]] = {}
  for object_index, unit in objects {
    for eh_index, section in unit.sections {
      if section.name != EH_FRAME or section.kind == abi.SHT_NULL { continue }
      let list = ehframe.frames(unit.name, section.data)?
      var entries: List[IndexedReloc] = []
      let relocations = unit.relocations[eh_index]
      let reloc_offsets = relocations.offsets
      let reloc_kinds = relocations.kinds
      let reloc_symbols = relocations.symbols
      let reloc_addends = relocations.addends
      for index in range(object.relocation_count(relocations)) {
        entries += [IndexedReloc(index: index, offset: reloc_offsets[index], kind: reloc_kinds[index], symbol: reloc_symbols[index], addend: reloc_addends[index])]
      }
      entries = entries |> sort-by .offset
      var next = 0
      var cie_sigs: Map[Str] = {}
      for frame in list {
        let end = frame.offset + frame.size
        var pending: List[IndexedReloc] = []
        while next < entries.len() and entries[next].offset < end {
          let entry = entries[next]
          pending += [IndexedReloc(index: entry.index, offset: entry.offset - frame.offset, kind: entry.kind, symbol: entry.symbol, addend: entry.addend)]
          next += 1
        }
        if frame.is_cie {
          let data = section.data.slice(frame.offset, length: frame.size)
          var key = data.hex()
          for entry in pending {
            key += f" {entry.offset} {entry.kind} {entry.addend} {cie_symbol_key(object_index, unit, entry.symbol)}"
          }
          cie_sigs[f"{frame.offset}"] = key
          continue
        }
        if pending.is_empty() or pending[0].symbol == 0 { continue }
        if pending[0].offset != 8 { continue }
        let function = target_of(objects, resolution, visible, object_index, pending[0].symbol)
        if function.ref == null { continue }
        let function_ref = function.ref ?? nothing_ref()
        let cie = cie_sigs.get(f"{frame.cie_offset}") ?? ""
        let body = trimmed(section.data.slice(frame.offset + 8, length: frame.size - 8)).hex()
        let raw = RawFde(object: object_index, cie: f"{cie}", body: body, relocations: pending[1..], drop_object: object_index, drop_section: eh_index, drop_index: pending[0].index)
        let key = ref_key(function_ref)
        let known = by_ref.get(key) ?? []
        by_ref[key] = known + [raw]
      }
    }
  }
  Ok(by_ref)
}

pure key_of(objects: List[object.Object], resolution: plan.Resolution, visible: Visible, fdes: Map[List[RawFde]], r: Ref, index: Int, index_of: Map[Int], uniques: List[Bool]) -> BuiltKey {
  let unit = objects[r.object]
  let section = unit.sections[r.section]
  var fixed = f"C {section.data.hex()} {section.flags}"
  var edges: List[Int] = []
  let records = fdes.get(ref_key(r)) ?? []
  fixed += f" fdes {records.len()}"
  for record in records {
    fixed += f" fde {record.cie} {record.body} n={record.relocations.len()}"
    for entry in record.relocations {
      let target = target_of(objects, resolution, visible, record.object, entry.symbol)
      let found = reference_of(objects, target, entry.addend, index, index_of, uniques)
      if found.edge >= 0 { edges += [found.edge] }
      fixed += f" o {entry.offset} k {entry.kind} {found.text}"
    }
  }
  let entries = unit.relocations[r.section]
  let entry_count = object.relocation_count(entries)
  fixed += f" rels {entry_count}"
  let entry_offsets = entries.offsets
  let entry_kinds = entries.kinds
  let entry_symbols = entries.symbols
  let entry_addends = entries.addends
  for entry_index in range(entry_count) {
    let target = target_of(objects, resolution, visible, r.object, entry_symbols[entry_index])
    let found = reference_of(objects, target, entry_addends[entry_index], index, index_of, uniques)
    if found.edge >= 0 { edges += [found.edge] }
    fixed += f" o {entry_offsets[entry_index]} k {entry_kinds[entry_index]} {found.text}"
  }
  BuiltKey(fixed: fixed, edges: edges)
}

pure intern_keys(keys: List[Str]) -> List[Int] {
  var table: Map[Int] = {}
  var colors: List[Int] = []
  var next = 0
  for key in keys {
    match table.get(key) {
      Ok(id) => { colors += [id] }
      Err(_) => {
        table[key] = next
        colors += [next]
        next += 1
      }
    }
  }
  colors
}

pure refine(keys: List[Str], edges: List[List[Int]]) -> List[Int] {
  var colors = intern_keys(keys)
  var count = 0
  for color in colors {
    if color + 1 > count { count = color + 1 }
  }
  var rounds = 0
  while count < keys.len() and rounds <= keys.len() {
    var table: Map[Int] = {}
    var updated: List[Int] = []
    var next = 0
    for i in range(keys.len()) {
      var key = f"{colors[i]}"
      for neighbor in edges[i] { key += f" {colors[neighbor]}" }
      match table.get(key) {
        Ok(id) => { updated += [id] }
        Err(_) => {
          table[key] = next
          updated += [next]
          next += 1
        }
      }
    }
    colors = updated
    if next == count { break }
    count = next
    rounds += 1
  }
  colors
}

pure display(objects: List[object.Object], r: Ref) -> Str {
  let unit = objects[r.object]
  f"{paths.label(unit.name)}:({unit.sections[r.section].name})"
}

## Folds identical sections of objects according to wanted.icf. The leader of each group is the first in input order
## that must keep a unique address, or else the first in input order.
export pure fold(objects: List[object.Object], wanted: request.Request, applied: versioning.Applied? = null) -> Result[Folded, failure.LinkError] {
  if wanted.icf == request.IcfOff { return Ok(Folded(objects: objects, groups: [])) }
  let resolution = symbols.resolve(objects, allow_multiple: wanted.allow_multiple_definition or wanted.noinhibit_exec)?
  let visible = visibility_of(objects, resolution, wanted, applied)
  var candidates: List[Ref] = []
  var index_of: Map[Int] = {}
  for object_index, unit in objects {
    for section_index, _ in unit.sections {
      if !is_eligible(unit, section_index) { continue }
      let r = Ref(object: object_index, section: section_index)
      index_of[ref_key(r)] = candidates.len()
      candidates += [r]
    }
  }
  if candidates.len() < 2 { return Ok(Folded(objects: objects, groups: [])) }
  let taken = compute_taken(objects, resolution, visible, wanted)
  var uniques: List[Bool] = []
  for r in candidates {
    let section = objects[r.object].sections[r.section]
    uniques += [needs_unique(section, taken.get(ref_key(r)) ?? false, wanted)]
  }
  let fdes = collect_fdes(objects, resolution, visible)?
  var keys: List[Str] = []
  var edges: List[List[Int]] = []
  for index, r in candidates {
    let built = key_of(objects, resolution, visible, fdes, r, index, index_of, uniques)
    keys += [built.fixed]
    edges += [built.edges]
  }
  let colors = refine(keys, edges)
  var class_order: List[Int] = []
  var members_of: Map[List[Int]] = {}
  for index in range(candidates.len()) {
    let color = colors[index]
    match members_of.get(f"{color}") {
      Ok(members) => { members_of[f"{color}"] = members + [index] }
      Err(_) => {
        members_of[f"{color}"] = [index]
        class_order += [color]
      }
    }
  }
  var fold_leader: Map[Int] = {}
  var tagged: List[Tagged] = []
  for color in class_order {
    let members = members_of.get(f"{color}") ?? []
    var leader = members[0]
    for member in members {
      if uniques[member] {
        leader = member
        break
      }
    }
    var member_names: List[Str] = []
    let leader_ref = candidates[leader]
    let leader_size = objects[leader_ref.object].sections[leader_ref.section].data.len()
    for member in members {
      if member == leader or uniques[member] { continue }
      fold_leader[f"{member}"] = leader
      member_names += [display(objects, candidates[member])]
    }
    if !member_names.is_empty() {
      tagged += [{leader: leader, group: Group(leader: display(objects, leader_ref), members: member_names, saved: leader_size * member_names.len())}]
    }
  }
  let groups = [item.group for item in tagged |> sort-by .leader]
  if fold_leader.is_empty() { return Ok(Folded(objects: objects, groups: [])) }
  var folded_to: Map[Ref] = {}
  var leader_alignment: Map[Int] = {}
  var dropped_relocs: Map[Bool] = {}
  for member in range(candidates.len()) {
    if let Ok(leader) = fold_leader.get(f"{member}") {
      let member_ref = candidates[member]
      let leader_ref = candidates[leader]
      folded_to[ref_key(member_ref)] = leader_ref
      let member_align = objects[member_ref.object].sections[member_ref.section].align
      let known_align = leader_alignment.get(ref_key(leader_ref)) ?? objects[leader_ref.object].sections[leader_ref.section].align
      if member_align > known_align { leader_alignment[ref_key(leader_ref)] = member_align }
      let raw_list = fdes.get(ref_key(member_ref)) ?? []
      for record in raw_list {
        dropped_relocs[f"{record.drop_object} {record.drop_section} {record.drop_index}"] = true
      }
    }
  }
  var result: List[object.Object] = []
  for object_index, unit in objects {
    var sections: List[object.Section] = []
    for section_index, section in unit.sections {
      let key = f"{object_index} {section_index}"
      var updated = section
      match folded_to.get(key) {
        Ok(_) => { updated = {...section, kind: abi.SHT_NULL, size: 0, data: b""} }
        Err(_) => {
          match leader_alignment.get(key) {
            Ok(align) => { updated = {...section, align: align} }
            Err(_) => ()
          }
        }
      }
      sections += [updated]
    }
    let symbol_table = unit.symbols
    var symbol_edits: List[object.SymbolEdit] = []
    for index in range(object.symbol_count(symbol_table)) {
      let tag = object.symbol_place_tag(symbol_table, index)
      if tag == object.PLACE_IN_SECTION {
        let local_section = symbol_table.sections[index]
        match folded_to.get(f"{object_index} {local_section}") {
          Ok(leader) => {
            let place = if leader.object == object_index { object.InSection(leader.section) } else { object.InObject(leader.object, leader.section) }
            symbol_edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), place: place})]
          }
          Err(_) => ()
        }
        continue
      }
      if tag == object.PLACE_IN_OBJECT {
        let owner = symbol_table.sections[index]
        let subsections = symbol_table.subsections
        let section = if subsections != null { subsections[index] } else { -1 }
        match folded_to.get(f"{owner} {section}") {
          Ok(leader) => { symbol_edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), place: object.InObject(leader.object, leader.section)})] }
          Err(_) => ()
        }
      }
    }
    let moved_symbols = object.update_symbols(symbol_table, symbol_edits)
    var moved_relocations: List[object.RelocationColumns] = []
    for section_index, entries in unit.relocations {
      let key = f"{object_index} {section_index}"
      match folded_to.get(key) {
        Ok(_) => moved_relocations += [object.empty_relocations()]
        Err(_) => {
          let entry_symbols = entries.symbols
          var rewritten_symbols = entry_symbols
          var changed = false
          for entry_index in range(object.relocation_count(entries)) {
            let drop_key = f"{object_index} {section_index} {entry_index}"
            if drop_key in dropped_relocs {
              rewritten_symbols[entry_index] = 0
              changed = true
            }
          }
          moved_relocations += [if changed { {...entries, symbols: rewritten_symbols} } else { entries }]
        }
      }
    }
    result += [{...unit, sections: sections, symbols: moved_symbols, relocations: moved_relocations}]
  }
  Ok(Folded(objects: result, groups: groups))
}
