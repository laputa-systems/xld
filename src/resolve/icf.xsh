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

pure is_exec(section: object.Section) -> Bool {
  section.flags.word_and(abi.SHF_EXECINSTR) != 0
}

pure is_gcc_except_table(name: Str) -> Bool {
  name == GCC_EXCEPT_TABLE or name.starts_with(".gcc_except_table.")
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

pure place_slot(objects: List[object.Object], offsets: List[Int], object_index: Int, table: object.SymbolColumns, index: Int) -> Int {
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[index]
    if section >= 0 and section < objects[object_index].sections.len() { return offsets[object_index] + section }
    return -1
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    if owner >= 0 and owner < objects.len() and section >= 0 and section < objects[owner].sections.len() {
      return offsets[owner] + section
    }
    return -1
  }
  -1
}

pure target_slot_of(objects: List[object.Object], resolution: plan.Resolution, offsets: List[Int], object_index: Int, index: Int) -> Int {
  let unit = objects[object_index]
  let table = unit.symbols
  if index <= 0 or index >= object.symbol_count(table) { return -1 }
  if index < unit.first_global { return place_slot(objects, offsets, object_index, table, index) }
  let name = symnames.symbol_key_at(table, index)
  match resolution.sites.get(name) {
    Ok(site) => place_slot(objects, offsets, site.object, objects[site.object].symbols, site.symbol)
    Err(_) => -1
  }
}

pure candidate_index(objects: List[object.Object], offsets: List[Int], candidate_of: List[Int], found: Ref) -> Int {
  if found.object < 0 or found.object >= offsets.len() { return -1 }
  if found.section < 0 or found.section >= objects[found.object].sections.len() { return -1 }
  candidate_of[offsets[found.object] + found.section]
}

pure reference_of(objects: List[object.Object], target: Target, addend: Int, self_index: Int, offsets: List[Int], candidate_of: List[Int], uniques: List[Bool]) -> Reference {
  if let imported = target.imported {
    var edge = -1
    if let found = target.ref {
      let candidate = candidate_index(objects, offsets, candidate_of, found)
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
    let candidate = candidate_index(objects, offsets, candidate_of, found)
    if candidate >= 0 and (candidate == self_index or !uniques[candidate]) {
      return Reference(edge: candidate, text: f"v {target.value} a {addend}")
    }
    return Reference(edge: -1, text: f"S {found.object} {found.section} v {target.value} a {addend}")
  }
  Reference(edge: -1, text: f"X {target.identity} v {target.value} a {addend}")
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

pure compute_taken(objects: List[object.Object], resolution: plan.Resolution, visible: Visible, wanted: request.Request, offsets: List[Int], section_total: Int, section_exec: List[Bool]) -> List[Int] {
  var taken = [0 for _ in range(section_total)]
  for name in [wanted.entry, wanted.init ?? "_init", wanted.fini ?? "_fini"] {
    if let Ok(site) = resolution.sites.get(name) {
      let slot = place_slot(objects, offsets, site.object, objects[site.object].symbols, site.symbol)
      if slot >= 0 { taken[slot] = 1 }
    }
  }
  for {key: name, value: _} in visible.exported {
    if let Ok(site) = resolution.sites.get(name) {
      let slot = place_slot(objects, offsets, site.object, objects[site.object].symbols, site.symbol)
      if slot >= 0 { taken[slot] = 1 }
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
        let slot = target_slot_of(objects, resolution, offsets, object_index, index)
        if slot >= 0 { taken[slot] = 1 }
      }
      continue
    }
    let amd64 = unit.machine == request.Amd64
    let symbol_count = object.symbol_count(unit.symbols)
    var cache: List[Int] = [-2 for _ in range(symbol_count)]
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 or section.name == EH_FRAME { continue }
      let own_slot = offsets[object_index] + section_index
      if !section_exec[own_slot] { taken[own_slot] = 1 }
      let relocations = unit.relocations[section_index]
      let entry_symbols = relocations.symbols
      let entry_kinds = relocations.kinds
      for entry_index in range(object.relocation_count(relocations)) {
        let symbol_index = entry_symbols[entry_index]
        var slot = -1
        if symbol_index >= 0 and symbol_index < symbol_count {
          slot = cache[symbol_index]
          if slot == -2 {
            slot = target_slot_of(objects, resolution, offsets, object_index, symbol_index)
            cache[symbol_index] = slot
          }
        }
        if slot >= 0 {
          let dst_exec = section_exec[slot]
          let kind = entry_kinds[entry_index]
          let call = if amd64 { kind == R_X86_64_PLT32 or kind == R_X86_64_PLTOFF64 } else { kind == R_AARCH64_JUMP26 or kind == R_AARCH64_CALL26 }
          if !dst_exec or !call { taken[slot] = 1 }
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

pure key_of(objects: List[object.Object], resolution: plan.Resolution, visible: Visible, fdes: Map[List[RawFde]], r: Ref, index: Int, offsets: List[Int], candidate_of: List[Int], uniques: List[Bool]) -> BuiltKey {
  let unit = objects[r.object]
  let records = fdes.get(ref_key(r)) ?? []
  var fixed = f"fdes {records.len()}"
  var edges: List[Int] = []
  for record in records {
    fixed += f" fde {record.cie} {record.body} n={record.relocations.len()}"
    for entry in record.relocations {
      let target = target_of(objects, resolution, visible, record.object, entry.symbol)
      let found = reference_of(objects, target, entry.addend, index, offsets, candidate_of, uniques)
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
    let found = reference_of(objects, target, entry_addends[entry_index], index, offsets, candidate_of, uniques)
    if found.edge >= 0 { edges += [found.edge] }
    fixed += f" o {entry_offsets[entry_index]} k {entry_kinds[entry_index]} {found.text}"
  }
  BuiltKey(fixed: fixed, edges: edges)
}

pure mix_hash(hash: Int, value: Int) -> Int {
  var mixed = hash.word_xor(value)
  mixed = mixed.word_xor(mixed.word_shr(33))
  mixed = mixed.word_shl(27).word_or(mixed.word_shr(37))
  mixed.word_xor(mixed.word_shr(29))
}

pure signature_hash(colors: List[Int], edges: List[List[Int]], index: Int) -> Int {
  let neighbors = edges[index]
  var hash = mix_hash(colors[index], neighbors.len())
  for neighbor in neighbors {
    hash = mix_hash(hash, colors[neighbor])
  }
  hash
}

pure same_signature(colors: List[Int], edges: List[List[Int]], left: Int, right: Int) -> Bool {
  if left == right { return true }
  if colors[left] != colors[right] { return false }
  let left_edges = edges[left]
  let right_edges = edges[right]
  if left_edges.len() != right_edges.len() { return false }
  for index in range(left_edges.len()) {
    if colors[left_edges[index]] != colors[right_edges[index]] { return false }
  }
  true
}

pure refine_classes(classes_in: List[List[Int]], colors_in: List[Int], edges: List[List[Int]]) -> List[List[Int]] {
  var colors = colors_in
  var classes = classes_in
  var next_color = 0
  for color in colors {
    if color + 1 > next_color { next_color = color + 1 }
  }
  var changed = true
  var rounds = 0
  while changed and !classes.is_empty() and rounds <= colors.len() {
    changed = false
    var next_classes: List[List[Int]] = []
    for members in classes {
      let old_color = colors[members[0]]
      var buckets: Map[List[Int]] = {}
      var groups: List[List[Int]] = []
      for index in members {
        let hash = signature_hash(colors, edges, index)
        let key = f"{hash}"
        let bucket = buckets.get(key) ?? []
        var found = -1
        for group_index in bucket {
          if same_signature(colors, edges, groups[group_index][0], index) {
            found = group_index
            break
          }
        }
        if found < 0 {
          found = groups.len()
          groups += [[index]]
          buckets[key] = bucket + [found]
        } else {
          groups[found] += [index]
        }
      }
      if groups.len() == 1 {
        next_classes += [members]
      } else {
        changed = true
        for group_index, group in groups {
          let color = if group_index == 0 { old_color } else { next_color + group_index - 1 }
          for index in group { colors[index] = color }
          if group.len() >= 2 { next_classes += [group] }
        }
        next_color += groups.len() - 1
      }
    }
    classes = next_classes
    rounds += 1
  }
  classes
}

pure display(objects: List[object.Object], r: Ref) -> Str {
  let unit = objects[r.object]
  f"{paths.label(unit.name)}:({unit.sections[r.section].name})"
}

# The content hash that buckets identical-looking sections. It stays interpreted (the native-lex
# translator does not cover Bytes.md5) and is called through a verified boundary from fold.
pure content_key(data: Bytes) -> Str {
  data.md5().hex()
}

## Folds identical sections of objects according to wanted.icf. The leader of each group is the first in input order
## that must keep a unique address, or else the first in input order.
export pure fold(objects: List[object.Object], wanted: request.Request, resolution: plan.Resolution, applied: versioning.Applied? = null) -> Result[Folded, failure.LinkError] {
  if wanted.icf == request.IcfOff { return Ok(Folded(objects: objects, groups: [])) }
  let visible = visibility_of(objects, resolution, wanted, applied)
  var candidates: List[Ref] = []
  var offsets: List[Int] = []
  var section_exec: List[Bool] = []
  var candidate_of: List[Int] = []
  var section_total = 0
  for object_index, unit in objects {
    offsets += [section_total]
    section_total += unit.sections.len()
    for section_index, section in unit.sections {
      let executable = section.flags.word_and(abi.SHF_EXECINSTR) != 0
      section_exec += [executable]
      var eligible = false
      if section.kind != abi.SHT_NULL and section.flags.word_and(abi.SHF_ALLOC) != 0 and section.size > 0 and section.kind != abi.SHT_NOBITS and section.name != EH_FRAME {
        let name = section.name
        let first = name.byte_at(0) ?? 0
        let looks_identifier = (first >= 65 and first <= 90) or (first >= 97 and first <= 122) or first == 95
        if !(looks_identifier and boundaries.is_identifier(name)) {
          if section.flags.word_and(abi.SHF_MERGE) == 0 or !merge.is_mergeable(unit, section_index) {
            if executable {
              eligible = name != ".init" and name != ".fini"
            } else {
              eligible = section.flags.word_and(abi.SHF_WRITE) == 0 or name.starts_with(".data.rel.ro") or name == GCC_EXCEPT_TABLE or name.starts_with(".gcc_except_table.")
            }
          }
        }
      }
      if !eligible { candidate_of += [-1]; continue }
      candidate_of += [candidates.len()]
      candidates += [Ref(object: object_index, section: section_index)]
    }
  }
  if candidates.len() < 2 { return Ok(Folded(objects: objects, groups: [])) }
  let taken = compute_taken(objects, resolution, visible, wanted, offsets, section_total, section_exec)
  var uniques: List[Bool] = []
  for r in candidates {
    let section = objects[r.object].sections[r.section]
    uniques += [needs_unique(section, taken[offsets[r.object] + r.section] != 0, wanted)]
  }
  let fdes = collect_fdes(objects, resolution, visible)?
  let n = candidates.len()
  var content_buckets: Map[List[Int]] = {}
  var content_reps: List[Ref] = []
  var content_sizes: List[Int] = []
  var content_of: List[Int] = [-1 for _ in range(n)]
  for index, r in candidates {
    let section = objects[r.object].sections[r.section]
    let data = section.data
    let bucket_key = f"{section.flags} {data.len()} {content_key(data)}"
    let bucket = content_buckets.get(bucket_key) ?? []
    var found = -1
    for group in bucket {
      let rep = content_reps[group]
      if data == objects[rep.object].sections[rep.section].data {
        found = group
        break
      }
    }
    if found < 0 {
      found = content_reps.len()
      content_reps += [r]
      content_sizes += [0]
      content_buckets[bucket_key] = bucket + [found]
    }
    content_sizes[found] = content_sizes[found] + 1
    content_of[index] = found
  }
  var group_members: List[List[Int]] = [[] for _ in range(content_reps.len())]
  for index in range(n) {
    let group = content_of[index]
    if content_sizes[group] >= 2 { group_members[group] += [index] }
  }
  var colors: List[Int] = [-1 for _ in range(n)]
  var edges: List[List[Int]] = [[] for _ in range(n)]
  var next_color = 0
  for index in range(n) {
    if content_sizes[content_of[index]] < 2 {
      colors[index] = next_color
      next_color += 1
    }
  }
  var active: List[List[Int]] = []
  for group_index in range(content_reps.len()) {
    if content_sizes[group_index] < 2 { continue }
    var table: Map[Int] = {}
    var subclasses: List[List[Int]] = []
    for index in group_members[group_index] {
      let built = key_of(objects, resolution, visible, fdes, candidates[index], index, offsets, candidate_of, uniques)
      edges[index] = built.edges
      match table.get(built.fixed) {
        Ok(sid) => { subclasses[sid] += [index] }
        Err(_) => {
          table[built.fixed] = subclasses.len()
          subclasses += [[index]]
        }
      }
    }
    for members in subclasses {
      let color = next_color
      next_color += 1
      for index in members { colors[index] = color }
      if members.len() >= 2 { active += [members] }
    }
  }
  let ordered = refine_classes(active, colors, edges) |> sort-by { |members| members[0] }
  var fold_leader: Map[Int] = {}
  var tagged: List[Tagged] = []
  for members in ordered {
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
  var dropped_by_section: Map[List[Int]] = {}
  var has_dropped = false
  var affected: List[Bool] = [false for _ in range(objects.len())]
  for member in range(candidates.len()) {
    if let Ok(leader) = fold_leader.get(f"{member}") {
      let member_ref = candidates[member]
      let leader_ref = candidates[leader]
      folded_to[ref_key(member_ref)] = leader_ref
      affected[member_ref.object] = true
      affected[leader_ref.object] = true
      let member_align = objects[member_ref.object].sections[member_ref.section].align
      let known_align = leader_alignment.get(ref_key(leader_ref)) ?? objects[leader_ref.object].sections[leader_ref.section].align
      if member_align > known_align { leader_alignment[ref_key(leader_ref)] = member_align }
      let raw_list = fdes.get(ref_key(member_ref)) ?? []
      for record in raw_list {
        let drop_key = f"{record.drop_object} {record.drop_section}"
        let drops = dropped_by_section.get(drop_key) ?? []
        dropped_by_section[drop_key] = drops + [record.drop_index]
        affected[record.drop_object] = true
        has_dropped = true
      }
    }
  }
  var result: List[object.Object] = []
  for object_index, unit in objects {
    if !affected[object_index] {
      result += [unit]
      continue
    }
    let section_count = unit.sections.len()
    var folded_here: List[Ref?] = [null for _ in range(section_count)]
    var any_folded = false
    var sections: List[object.Section] = []
    for section_index, section in unit.sections {
      let key = f"{object_index} {section_index}"
      var updated = section
      match folded_to.get(key) {
        Ok(leader) => {
          folded_here[section_index] = leader
          any_folded = true
          updated = object.discarded_section()
        }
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
    var moved_symbols = symbol_table
    if any_folded or symbol_table.subsections != null {
      var symbol_edits: List[object.SymbolEdit] = []
      for index in range(object.symbol_count(symbol_table)) {
        let tag = object.symbol_place_tag(symbol_table, index)
        if tag == object.PLACE_IN_SECTION {
          let local_section = symbol_table.sections[index]
          if local_section >= 0 and local_section < section_count {
            if let leader = folded_here[local_section] {
              let place = if leader.object == object_index { object.InSection(leader.section) } else { object.InObject(leader.object, leader.section) }
              symbol_edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), place: place})]
            }
          }
          continue
        }
        if tag == object.PLACE_IN_OBJECT {
          let owner = symbol_table.sections[index]
          let subsections = symbol_table.subsections
          let section = if subsections != null { subsections[index] } else { -1 }
          var leader: Ref? = null
          if owner == object_index {
            if section >= 0 and section < section_count { leader = folded_here[section] }
          } else {
            match folded_to.get(f"{owner} {section}") {
              Ok(found) => { leader = found }
              Err(_) => ()
            }
          }
          if let found = leader {
            symbol_edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), place: object.InObject(found.object, found.section)})]
          }
        }
      }
      moved_symbols = object.update_symbols(symbol_table, symbol_edits)
    }
    var moved_relocations = unit.relocations
    if any_folded or has_dropped {
      var rewritten_relocations: List[object.RelocationColumns] = []
      for section_index, entries in unit.relocations {
        var replaced = false
        if section_index < section_count {
          if let folded = folded_here[section_index] {
            let _ = folded
            rewritten_relocations += [object.empty_relocations()]
            replaced = true
          }
        }
        if replaced { continue }
        if !has_dropped {
          rewritten_relocations += [entries]
          continue
        }
        match dropped_by_section.get(f"{object_index} {section_index}") {
          Ok(drops) => {
            var rewritten_symbols = entries.symbols
            for drop in drops { rewritten_symbols[drop] = 0 }
            rewritten_relocations += [{...entries, symbols: rewritten_symbols}]
          }
          Err(_) => rewritten_relocations += [entries]
        }
      }
      moved_relocations = rewritten_relocations
    }
    result += [{...unit, sections: sections, symbols: moved_symbols, relocations: moved_relocations}]
  }
  Ok(Folded(objects: result, groups: groups))
}
