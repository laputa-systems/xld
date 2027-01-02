##! Merges equal entries of mergeable sections (SHF_MERGE, with or without SHF_STRINGS) into sections of the linker's object.
##! The output's .comment is always such a section, carrying the donor's identification string.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.request
use src.debug.xxh3
use src.layout.debug_sort

## The input objects with their merged sections discarded, and the sections that replace them. part.sections[k] is
## section FIRST_SECTION + k of the linker's object, which is objects[objects.len()]: join the part first.
export type Merged = {objects: List[object.Object], part: linker.Part}

## Where the part's first section lands in the linker's object, after its null section.
export const FIRST_SECTION = 1

## The identification string the donor writes into .comment.
export const COMMENT_VERSION = "mold 3.1.0 (8293c8b8f50c0fddb35cfb02ec1af445732841c0; compatible with GNU ld)"

# One merged output section: input sections with equal name, flags, type and entry size.
type Group = {name: Str, kind: Int, flags: Int, entry_size: Int, align: Int, size: Int}

# One merged input section: its group, where each entry starts, and which entry each one is.
type Split = {group: Int, starts: List[Int], entries: List[Int]}

# The offset of every entry in its group's section, and the sections themselves.
type Laid = {offsets: List[Int], sections: List[object.Section]}

type Entries = {
  groups: List[Group],
  splits: List[Map[Int, Split]],
  data: List[Bytes],
  group_of: List[Int],
  align: List[Int],
  members: List[List[Int]],
  near: List[Bool],
}

# The distance from a PC-relative displacement to the end of the instruction, which the assembler subtracts from the
# offset it names when writing the addend. It is the displacement's width for instructions without a trailing
# immediate. Kept here so as not to touch the processor modules, which other units own.
pure pc_bias(machine: request.Machine, kind: Int) -> Int {
  match machine {
    request.Amd64 => {
      if kind == 2 or kind == 4 or kind == 9 or kind == 41 or kind == 42 { return 4 }
      if kind == 13 { return 2 }
      if kind == 15 { return 1 }
      if kind == 24 { return 8 }
      0
    }
    request.Arm64 => 0
  }
}

# Names as the donor groups them: GCC puts the symbol name in .rodata.str1.1 sections.
pure group_name(section: object.Section) -> Str {
  if !section.name.starts_with(".rodata.") { return section.name }
  if section.flags.word_and(abi.SHF_STRINGS) != 0 { return f".rodata.str{section.entry_size}.{section.align}" }
  f".rodata.cst{section.entry_size}"
}

pure is_candidate(unit: object.Object, index: Int) -> Bool {
  let section = unit.sections[index]
  if section.flags.word_and(abi.SHF_MERGE) == 0 { return false }
  if section.flags.word_and(abi.SHF_TLS) != 0 or section.kind != abi.SHT_PROGBITS { return false }
  if section.entry_size <= 0 or section.size == 0 or section.data.len() != section.size { return false }
  if section.size % section.entry_size != 0 { return false }
  object.relocation_count(unit.relocations[index]) == 0
}

pure is_zero(data: Bytes, at: Int, width: Int) -> Bool {
  for offset in range(width) {
    if (data.byte_at(at + offset) ?? 1) != 0 { return false }
  }
  true
}

# Where each string starts, or nothing when the last one has no terminator.
pure string_starts(data: Bytes, width: Int) -> List[Int]? {
  var starts: List[Int] = []
  var at = 0
  while at < data.len() {
    starts += [at]
    if width == 1 {
      let end = data.find(b"\0", start: at)
      if end == null { return null }
      at = end + 1
    } else {
      var end = at
      while end < data.len() and !is_zero(data, end, width) { end += width }
      if end >= data.len() { return null }
      at = end + width
    }
  }
  starts
}

pure entry_starts(section: object.Section) -> List[Int]? {
  if section.flags.word_and(abi.SHF_STRINGS) != 0 { return string_starts(section.data, section.entry_size) }
  [index * section.entry_size for index in range(section.size / section.entry_size)]
}

pure aligned(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure zeros(count: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(count) {
    Ok(padding) => Ok(padding)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {count} bytes"))
  }
}

# Splits every mergeable section into entries and numbers the distinct ones in order of first appearance. A non-null
# comment adds its NUL-terminated text to the .comment section, creating that section when no input has one.
pure collect(objects: List[object.Object], comment: Str?) -> Entries {
  let dwarf32 = debug_sort.classes(objects)
  var groups: List[Group] = []
  var group_ids: Map[Int] = {}
  var splits: List[Map[Int, Split]] = []
  for unit in objects { splits += [{}] }
  var entry_ids: Map[Int] = {}
  var data: List[Bytes] = []
  var group_of: List[Int] = []
  var align: List[Int] = []
  var members: List[List[Int]] = []
  var near: List[Bool] = []
  for object_index, unit in objects {
    for index, section in unit.sections {
      let candidate = is_candidate(unit, index)
      if !candidate { continue }
      let starts = entry_starts(section) ?? []
      if starts.is_empty() { continue }
      let key = f"{section.flags} {section.kind} {section.entry_size} {group_name(section)}"
      var group = group_ids.get(key) ?? -1
      if group < 0 {
        group = groups.len()
        group_ids[key] = group
        groups += [Group(name: group_name(section), kind: section.kind, flags: section.flags, entry_size: section.entry_size, align: 1, size: 0)]
        members += [[]]
      }
      var entries: List[Int] = []
      for position, start in starts {
        let stop = if position + 1 < starts.len() { starts[position + 1] } else { section.size }
        let content = section.data.slice(start, length: stop - start)
        let entry_key = f"{group} {content.hex()}"
        var entry = entry_ids.get(entry_key) ?? -1
        if entry < 0 {
          entry = data.len()
          entry_ids[entry_key] = entry
          data += [content]
          group_of += [group]
          align += [section.align]
          members[group] += [entry]
          near += [dwarf32[object_index]]
        } else {
          if section.align > align[entry] { align[entry] = section.align }
          if dwarf32[object_index] { near[entry] = true }
        }
        entries += [entry]
      }
      splits[object_index][index] = Split(group: group, starts: starts, entries: entries)
    }
  }
  if comment != null {
    let text = comment ?? ""
    var group = -1
    for index, item in groups {
      if item.name == ".comment" and item.kind == abi.SHT_PROGBITS { group = index }
    }
    if group < 0 {
      group = groups.len()
      groups += [Group(name: ".comment", kind: abi.SHT_PROGBITS, flags: abi.SHF_MERGE + abi.SHF_STRINGS, entry_size: 1, align: 1, size: 0)]
      members += [[]]
    }
    let content = bytes.concat([bytes.from_text(text), b"\0"])
    let entry_key = f"{group} {content.hex()}"
    var entry = entry_ids.get(entry_key) ?? -1
    if entry < 0 {
      entry = data.len()
      entry_ids[entry_key] = entry
      data += [content]
      group_of += [group]
      align += [1]
      members[group] += [entry]
      near += [false]
    }
  }
  Entries(groups: groups, splits: splits, data: data, group_of: group_of, align: align, members: members, near: near)
}

pure measured(found: Entries, entries: List[Int]) -> Int {
  var size = 0
  for entry in entries {
    size = aligned(size, found.align[entry]) + found.data[entry].len()
  }
  size
}

pure next_power_of_two(value: Int) -> Int {
  var result = 1
  while result < value { result = result * 2 }
  result
}

pure bucket_count(entries: Int) -> Int {
  let sized = next_power_of_two(if entries < 1 { 1 } else { entries * 3 / 2 })
  if sized < 16384 { 16384 } else { sized }
}

# Places every entry in its hash shard's open-addressed slots. Null when 256 probes do not find a free slot.
pure fill_table(data: List[Bytes], entries: List[Int], nbuckets: Int) -> List[Int]? {
  let shard_size = nbuckets / 64
  var slots = [0 - 1 for _ in range(nbuckets)]
  for entry in entries {
    let hash = xxh3.of(data[entry])
    let begin = hash.word_and(nbuckets - 1)
    let shard_begin = begin - (begin % shard_size)
    var placed = false
    var step = 0
    while step < 256 and !placed {
      let at = shard_begin + ((begin + step) % shard_size)
      if slots[at] < 0 {
        slots[at] = entry
        placed = true
      }
      step += 1
    }
    if !placed { return null }
  }
  slots
}

pure earlier(found: Entries, a: Int, b: Int) -> Bool {
  let first = found.data[a]
  let second = found.data[b]
  if first.len() != second.len() { return first.len() < second.len() }
  let compared = first.compare(second)
  if compared.equal { return false }
  compared.left < compared.right
}

pure sort_run(found: Entries, items: List[Int]) -> List[Int] {
  var out = items
  if out.len() < 2 { return out }
  for index in range(1, out.len()) {
    let item = out[index]
    var at = index
    while at > 0 and earlier(found, item, out[at - 1]) {
      out[at] = out[at - 1]
      at -= 1
    }
    out[at] = item
  }
  out
}

# The entries of one shard in the donor's deterministic bucket order: the wrapped end of the circular shard first,
# then each contiguous run sorted by length and bytes.
pure shard_order(found: Entries, table: List[Int], shard: Int, shard_size: Int) -> List[Int] {
  let begin = shard * shard_size
  var end = begin + shard_size
  var head: List[Int] = []
  while end > begin and table[end - 1] >= 0 {
    end -= 1
    head += [table[end]]
  }
  var result: List[Int] = []
  var pending = head
  var at = begin
  while at < end {
    while at < end and table[at] >= 0 {
      pending += [table[at]]
      at += 1
    }
    result += sort_run(found, pending)
    pending = []
    while at < end and table[at] < 0 { at += 1 }
  }
  if !pending.is_empty() { result += sort_run(found, pending) }
  result
}

pure lay_out(found: Entries, sort: Bool, force: Bool) -> Result[Laid, failure.LinkError] {
  var offsets = [0 for _ in found.data]
  var sections: List[object.Section] = []
  for index, group in found.groups {
    let entries = found.members[index]
    let use_near = sort and debug_sort.merged_eligible(group.name, group.flags, force, measured(found, entries))
    var group_align = 1
    for entry in entries {
      if found.align[entry] > group_align { group_align = found.align[entry] }
    }
    if entries.is_empty() {
      sections += [object.Section(name: group.name, kind: group.kind, flags: group.flags, align: group.align, entry_size: group.entry_size, size: 0, link: 0, info: 0, data: b"")]
      continue
    }
    var nbuckets = bucket_count(entries.len())
    var table = fill_table(found.data, entries, nbuckets)
    var tries = 0
    while table == null and tries < 8 {
      nbuckets = nbuckets * 2
      table = fill_table(found.data, entries, nbuckets)
      tries += 1
    }
    let slots = table ?? []
    let shard_size = nbuckets / 64
    var orders: List[List[Int]] = []
    for shard in range(64) { orders += [shard_order(found, slots, shard, shard_size)] }
    var near_sizes = [0 for _ in range(64)]
    var far_sizes = [0 for _ in range(64)]
    for shard, order in orders {
      var near_size = 0
      var far_size = 0
      for entry in order {
        let align = if found.align[entry] < 1 { 1 } else { found.align[entry] }
        if use_near and found.near[entry] {
          near_size = aligned(near_size, align)
          offsets[entry] = near_size
          near_size += found.data[entry].len()
        } else {
          far_size = aligned(far_size, align)
          offsets[entry] = far_size
          far_size += found.data[entry].len()
        }
      }
      near_sizes[shard] = near_size
      far_sizes[shard] = far_size
    }
    var near_base = [0 for _ in range(64)]
    var far_base = [0 for _ in range(64)]
    var cursor = 0
    for shard in range(64) {
      cursor = aligned(cursor, group_align)
      near_base[shard] = cursor
      cursor += near_sizes[shard]
    }
    for shard in range(64) {
      cursor = aligned(cursor, group_align)
      far_base[shard] = cursor
      cursor += far_sizes[shard]
    }
    cursor = aligned(cursor, group_align)
    for shard, order in orders {
      for entry in order {
        if use_near and found.near[entry] {
          offsets[entry] += near_base[shard]
        } else {
          offsets[entry] += far_base[shard]
        }
      }
    }
    var ordered_entries: List[Int] = []
    for shard, order in orders {
      for entry in order {
        if use_near and found.near[entry] { ordered_entries += [entry] }
      }
    }
    for shard, order in orders {
      for entry in order {
        if !(use_near and found.near[entry]) { ordered_entries += [entry] }
      }
    }
    var parts: List[Bytes] = []
    var at = 0
    for entry in ordered_entries {
      let start = offsets[entry]
      if start > at { parts += [zeros(start - at)?] }
      parts += [found.data[entry]]
      at = start + found.data[entry].len()
    }
    if cursor > at { parts += [zeros(cursor - at)?] }
    sections += [object.Section(name: group.name, kind: group.kind, flags: group.flags, align: group_align, entry_size: group.entry_size, size: cursor, link: 0, info: 0, data: bytes.concat(parts))]
  }
  Ok(Laid(offsets: offsets, sections: sections))
}

# The entry of split that contains value, or -1.
pure locate(split: Split, size: Int, value: Int) -> Int {
  if value < 0 or value >= size { return -1 }
  var low = 0
  var high = split.starts.len()
  while high - low > 1 {
    let middle = (low + high) / 2
    if split.starts[middle] <= value { low = middle } else { high = middle }
  }
  low
}

pure refusal(unit: object.Object, what: Str) -> failure.LinkError {
  failure.malformed(unit.name, what)
}

# Rewrites one object. A symbol in a merged section moves to its entry. A relocation against a section symbol picks
# the entry holding the offset it names, then refers to a new section symbol of the merged section. In an executable
# section, a PC-relative relocation's addend carries the displacement bias, so the offset it names adds that back.
pure rewrite(unit: object.Object, object_index: Int, owner: Int, found: Entries, offsets: List[Int]) -> Result[object.Object, failure.LinkError] {
  let object_splits = found.splits[object_index]
  var merged: List[Int] = []
  var order: List[Int] = []
  var fresh: Map[Int, Int] = {}
  for index in range(unit.sections.len()) {
    if let Ok(split) = object_splits.get(index) {
      merged += [index]
      if split.group not in order { order += [split.group] }
    }
  }
  if merged.is_empty() { return Ok(unit) }
  for position, group in order { fresh[group] = unit.first_global + position }
  let shift = order.len()

  let symbol_table = unit.symbols
  let table_sections = symbol_table.sections
  let table_values = symbol_table.values
  var moved_edits: List[object.SymbolEdit] = []
  for index in range(object.symbol_count(symbol_table)) {
    let tag = object.symbol_place_tag(symbol_table, index)
    if tag != object.PLACE_IN_SECTION { continue }
    let section_index = table_sections[index]
    if let Ok(split) = object_splits.get(section_index) {
      let value = table_values[index]
      let entry = locate(split, unit.sections[section_index].size, value)
      if entry < 0 { return Err(refusal(unit, f"symbol {symbol_table.names[index]} lies outside section {unit.sections[section_index].name}")) }
      let moved_value = offsets[split.entries[entry]] + value - split.starts[entry]
      moved_edits += [object.SymbolEdit(index: index, entry: {...object.symbol_at(symbol_table, index), value: moved_value, place: object.InObject(owner, FIRST_SECTION + split.group)})]
    }
  }
  let moved = object.update_symbols(symbol_table, moved_edits)
  var sections_symbols: List[object.Symbol] = []
  for group in order {
    sections_symbols += [object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(owner, FIRST_SECTION + group))]
  }
  let symbols = object.concat_symbols(
    object.concat_symbols(object.slice_symbols(moved, 0, unit.first_global), object.columns_of_symbols(sections_symbols)),
    object.slice_symbols(moved, unit.first_global, object.symbol_count(moved)),
  )

  let symbols_len = object.symbol_count(symbol_table)
  var section_target = [-1 for _ in range(symbols_len)]
  for index in range(symbols_len) {
    let kind = object.symbol_kind(symbol_table, index)
    if kind != abi.STT_SECTION { continue }
    let tag = object.symbol_place_tag(symbol_table, index)
    if tag != object.PLACE_IN_SECTION { continue }
    let place = table_sections[index]
    if let Ok(_) = object_splits.get(place) { section_target[index] = place }
  }
  var biases: Map[Int, Int] = {}
  var relocations: List[object.RelocationColumns] = []
  for index, entries in unit.relocations {
    let site = unit.sections[index]
    let executable = site.flags.word_and(abi.SHF_EXECINSTR) != 0
    let count = object.relocation_count(entries)
    let old_symbols = entries.symbols
    let old_addends = entries.addends
    let old_kinds = entries.kinds
    var rewritten_symbols = old_symbols
    var rewritten_addends = old_addends
    var changed = false
    for entry_index in range(count) {
      let symbol_index = old_symbols[entry_index]
      let kind = old_kinds[entry_index]
      let addend = old_addends[entry_index]
      let new_symbol = if symbol_index >= unit.first_global { symbol_index + shift } else { symbol_index }
      let target = section_target[symbol_index]
      if target >= 0 {
        if let Ok(split) = object_splits.get(target) {
          let value = table_values[symbol_index] + addend
          # An instruction reads S + A - P + bias, so its addend names offset A + bias in the section; data reads
          # S + A - P, so its addend names offset A directly.
          var bias = 0
          if executable {
            var cached = biases.get(kind) ?? -1
            if cached < 0 {
              cached = pc_bias(unit.machine, kind)
              biases[kind] = cached
            }
            bias = cached
          }
          let size = unit.sections[target].size
          let found_entry = locate(split, size, value + bias)
          if found_entry < 0 { return Err(refusal(unit, f"a relocation in {site.name} lies outside section {unit.sections[target].name}")) }
          let start = offsets[split.entries[found_entry]]
          rewritten_symbols[entry_index] = fresh[split.group] ?? 0
          # The bias cancels: the new addend is the entry's new start plus the old offset within it, still measured
          # from the instruction's end.
          rewritten_addends[entry_index] = start + value - split.starts[found_entry]
          changed = true
          continue
        }
      }
      if new_symbol != symbol_index {
        rewritten_symbols[entry_index] = new_symbol
        changed = true
      }
    }
    relocations += [if changed { {...entries, symbols: rewritten_symbols, addends: rewritten_addends} } else { entries }]
  }

  var sections = unit.sections
  for index in merged {
    sections[index] = object.discarded_section()
  }
  for index in range(sections.len()) {
    let section = sections[index]
    if section.kind == abi.SHT_GROUP and section.info >= unit.first_global and section.info < object.symbol_count(symbol_table) {
      sections[index] = {...section, info: section.info + shift}
    }
  }
  Ok({...unit, sections: sections, symbols: symbols, first_global: unit.first_global + shift, relocations: relocations})
}

## Where a place lies in a mergeable section: the identity of its entry and the offset inside the entry.
export type Fragment = {key: Str, offset: Int}

## Whether merge splits the section into entries.
export pure is_mergeable(unit: object.Object, index: Int) -> Bool {
  if !is_candidate(unit, index) { return false }
  let starts = entry_starts(unit.sections[index]) ?? []
  !starts.is_empty()
}

## The identity and within-entry offset of a place in a mergeable section, or null when merge leaves the section
## whole or the place is outside it.
export pure fragment_at(unit: object.Object, index: Int, offset: Int) -> Fragment? {
  if !is_candidate(unit, index) { return null }
  let section = unit.sections[index]
  let starts = entry_starts(section) ?? []
  if starts.is_empty() or offset < 0 or offset >= section.size { return null }
  var low = 0
  var high = starts.len()
  while high - low > 1 {
    let middle = (low + high) / 2
    if starts[middle] <= offset { low = middle } else { high = middle }
  }
  let start = starts[low]
  let stop = if low + 1 < starts.len() { starts[low + 1] } else { section.size }
  let content = section.data.slice(start, length: stop - start)
  Fragment(key: f"{section.flags} {section.kind} {section.entry_size} {group_name(section)}|{content.hex()}", offset: offset - start)
}

## Merges the equal entries of mergeable sections across all objects, keeping the first of each in input order.
## A section is left alone when it has relocations, is not loaded, or does not split into whole entries. A non-null
## comment is added to the merged .comment section.
export pure merge(objects: List[object.Object], comment: Str? = null, sort_debug: Bool = false) -> Result[Merged, failure.LinkError] {
  let found = collect(objects, comment)
  if found.groups.is_empty() { return Ok(Merged(objects: objects, part: linker.Part(sections: [], symbols: [], relocations: []))) }
  let laid = lay_out(found, sort_debug and debug_sort.mixed(objects), sort_debug)?
  var rewritten: List[object.Object] = []
  for index, unit in objects { rewritten += [rewrite(unit, index, objects.len(), found, laid.offsets)?] }
  Ok(Merged(objects: rewritten, part: linker.Part(sections: laid.sections, symbols: [], relocations: [[] for _ in laid.sections])))
}
