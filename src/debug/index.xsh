##! Builds the .gdb_index name hash table, constant pool and serialized tables.
##! Donor: mold elf/gdb_index.rs read_inputs, build_tables and write, including the sharded map order.

use src.contracts.failure
use src.debug.dwarf
use src.debug.inputs
use src.debug.reader
use src.debug.words as w

## One unique public name and its reserved slots.
export type Entry = {name: Bytes, gdb_hash: Int, count: Int, type_vector_offset: Int, name_offset: Int}

## One occurrence of a public name in a unit.
export type Occurrence = {entry: Int, idx: Int, kind: Int}

## A compilation unit with its public names interned.
export type InternedCompunit = {offset: Int, size: Int, file: Int, shndx: Int, names: List[Occurrence]}

## A type unit with its public names interned.
export type InternedTypeunit = {offset: Int, type_die_offset: Int, signature: Int, file: Int, shndx: Int, names: List[Occurrence]}

## The prepared index before output unit offsets and address ranges are known.
export type Index = {cus: List[InternedCompunit], tus: List[InternedTypeunit], entries: List[Entry], order: List[Int], type_pool_size: Int, name_pool_size: Int, ht_size: Int, has_info: Bool}

const HLL_REGISTERS = 2048
const HLL_ALPHA = 0.79402
const HLL_MUL = -7046029254386353131
const MIN_NBUCKETS = 16384
const NUM_SHARDS = 64
const MAX_RETRY = 256
const HIT_BITS = 2047
const U32_MASK = 4294967295

pure power_of_two_ceil(value: Int) -> Int {
  var size = 1
  while size < value { size = size * 2 }
  size
}

pure collect_registers(units: inputs.Units) -> List[Int] {
  var registers = [0 for _ in range(HLL_REGISTERS)]
  for cu in units.cus {
    for record in cu.names {
      let mixed = w.mul(record.hash, HLL_MUL)
      let register = mixed.word_and(HIT_BITS)
      let value = w.leading_zeros(mixed) + 1
      if value > registers[register] { registers[register] = value }
    }
  }
  for tu in units.tus {
    for record in tu.names {
      let mixed = w.mul(record.hash, HLL_MUL)
      let register = mixed.word_and(HIT_BITS)
      let value = w.leading_zeros(mixed) + 1
      if value > registers[register] { registers[register] = value }
    }
  }
  registers
}

pure cardinality(registers: List[Int]) -> Int {
  var powers: List[Float] = [1.0]
  for index in range(65) {
    let last = powers[powers.len() - 1]
    powers += [last / 2.0]
  }
  var z = 0.0
  for value in registers { z = z + powers[value] }
  let estimate = HLL_ALPHA * (HLL_REGISTERS * HLL_REGISTERS).float() / z
  estimate.floor() ?? 0
}

pure gdb_hash(name: Bytes) -> Int {
  var hash = 0
  for index in range(name.len()) {
    var c = name.byte_at(index) ?? 0
    if c >= 65 and c <= 90 { c += 32 }
    hash = (hash * 67 + c - 113).word_and(U32_MASK)
  }
  hash
}

pure pad_left(value: Int, width: Int) -> Str {
  var text = ""
  var rest = value
  if rest == 0 { text = "0" }
  while rest > 0 {
    let digit = rest % 10
    text = "0123456789".byte_slice(digit, length: 1) + text
    rest = rest / 10
  }
  while text.byte_len() < width { text = "0" + text }
  text
}

pure sort_key(name: Bytes) -> Str {
  pad_left(name.len(), 10) + name.hex()
}

pure sorted_entries(buckets: List[Int], entries: List[Entry], nbuckets: Int) -> List[Int] {
  let shard_size = nbuckets / NUM_SHARDS
  var order: List[Int] = []
  for shard in range(NUM_SHARDS) {
    let begin = shard * shard_size
    var end = begin + shard_size
    var vec: List[Int] = []
    while begin < end and buckets[end - 1] != -1 {
      end -= 1
      vec += [end]
    }
    var cursor = begin
    var last = 0
    while cursor < end {
      while cursor < end and buckets[cursor] != -1 {
        vec += [cursor]
        cursor += 1
      }
      if vec.len() > last {
        let prefix = vec[..last]
        let suffix = vec[last..] |> sort-by { |index| sort_key(entries[buckets[index]].name) }
        vec = prefix + suffix
      }
      last = vec.len()
      while cursor < end and buckets[cursor] == -1 { cursor += 1 }
    }
    for slot in vec { order += [buckets[slot]] }
  }
  order
}

## Reads every name, interns it in the donor's sharded map order, and lays out the pools.
export pure prepare_index(units: inputs.Units) -> Result[Index, failure.LinkError] {
  let registers = collect_registers(units)
  let estimate = cardinality(registers)
  let wanted = estimate * 3 / 2
  let candidate = power_of_two_ceil(wanted)
  let nbuckets = if candidate > MIN_NBUCKETS { candidate } else { MIN_NBUCKETS }
  let shard_mask = nbuckets / NUM_SHARDS - 1
  var buckets = [-1 for _ in range(nbuckets)]
  var entries: List[Entry] = []
  var lookup: Map[Int] = {}
  var cus: List[InternedCompunit] = []
  var tus: List[InternedTypeunit] = []
  for cu in units.cus {
    var occurrences: List[Occurrence] = []
    for record in cu.names {
      let key = record.name.hex()
      var entry_id = lookup.get(key) ?? -1
      if entry_id < 0 {
        entry_id = entries.len()
        entries += [Entry(name: record.name, gdb_hash: gdb_hash(record.name), count: 0, type_vector_offset: 0, name_offset: 0)]
        lookup[key] = entry_id
        let begin = record.hash.word_and(nbuckets - 1)
        var placed = false
        for attempt in range(MAX_RETRY) {
          let slot = begin.word_and(shard_mask.word_xor(-1)).word_or((begin + attempt).word_and(shard_mask))
          if buckets[slot] == -1 {
            buckets[slot] = entry_id
            placed = true
            break
          }
        }
        if !placed { return Err(failure.LinkError.Usage(message: "the concurrent map is full")) }
      }
      let count = entries[entry_id].count + 1
      entries[entry_id].count = count
      occurrences += [Occurrence(entry: entry_id, idx: count, kind: record.kind)]
    }
    cus += [InternedCompunit(offset: cu.offset, size: cu.size, file: cu.file, shndx: cu.shndx, names: occurrences)]
  }
  for tu in units.tus {
    var occurrences: List[Occurrence] = []
    for record in tu.names {
      let key = record.name.hex()
      var entry_id = lookup.get(key) ?? -1
      if entry_id < 0 {
        entry_id = entries.len()
        entries += [Entry(name: record.name, gdb_hash: gdb_hash(record.name), count: 0, type_vector_offset: 0, name_offset: 0)]
        lookup[key] = entry_id
        let begin = record.hash.word_and(nbuckets - 1)
        var placed = false
        for attempt in range(MAX_RETRY) {
          let slot = begin.word_and(shard_mask.word_xor(-1)).word_or((begin + attempt).word_and(shard_mask))
          if buckets[slot] == -1 {
            buckets[slot] = entry_id
            placed = true
            break
          }
        }
        if !placed { return Err(failure.LinkError.Usage(message: "the concurrent map is full")) }
      }
      let count = entries[entry_id].count + 1
      entries[entry_id].count = count
      occurrences += [Occurrence(entry: entry_id, idx: count, kind: record.kind)]
    }
    tus += [InternedTypeunit(offset: tu.offset, type_die_offset: tu.type_die_offset, signature: tu.signature, file: tu.file, shndx: tu.shndx, names: occurrences)]
  }
  let order = sorted_entries(buckets, entries, nbuckets)
  var type_pool_size = 0
  var name_pool_size = 0
  for entry_id in order {
    let entry = entries[entry_id]
    type_pool_size += entry.count * 4 + 4
    name_pool_size += entry.name.len() + 1
  }
  var type_at = 0
  var name_at = type_pool_size
  for entry_id in order {
    entries[entry_id].type_vector_offset = type_at
    entries[entry_id].name_offset = name_at
    type_at += entries[entry_id].count * 4 + 4
    name_at += entries[entry_id].name.len() + 1
  }
  let ht_size = power_of_two_ceil(entries.len() * 5 / 4 + 1)
  Ok(Index(cus: cus, tus: tus, entries: entries, order: order, type_pool_size: type_pool_size, name_pool_size: name_pool_size, ht_size: ht_size, has_info: units.has_info))
}

pure u32_words(values: List[Int]) -> Bytes {
  var octets: List[Int] = []
  for value in values {
    octets += [value.word_shr(0).word_and(255), value.word_shr(8).word_and(255), value.word_shr(16).word_and(255), value.word_shr(24).word_and(255)]
  }
  bytes.from_ints(octets) ?? b""
}

## A compilation unit whose offset and size changed during --compact-debug: old output-section offset to the new
## offset and size.
export type Moved = {old: Int, offset: Int, size: Int}

## Rebased unit offsets, address ranges and the serialized `.gdb_index`, or null when there is no `.debug_info`.
export pure write_index(index: Index, positions: List[List[Int?]], sections: dwarf.RangeSections, moved: List[Moved] = []) -> Result[Bytes?, failure.LinkError] {
  if !index.has_info { return Ok(null) }
  var cus: List[InternedCompunit] = []
  for cu in index.cus {
    if cu.file < 0 or cu.file >= positions.len() { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    let row = positions[cu.file]
    if cu.shndx < 0 or cu.shndx >= row.len() { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    let place = row[cu.shndx]
    if place == null { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    cus += [{...cu, offset: w.add(cu.offset, place ?? 0)}]
  }
  var tus: List[InternedTypeunit] = []
  for tu in index.tus {
    if tu.file < 0 or tu.file >= positions.len() { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    let row = positions[tu.file]
    if tu.shndx < 0 or tu.shndx >= row.len() { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    let place = row[tu.shndx]
    if place == null { return Err(failure.LinkError.Usage(message: "--gdb-index: .debug_info is not in the output")) }
    tus += [{...tu, offset: w.add(tu.offset, place ?? 0)}]
  }
  if !moved.is_empty() {
    var shifts: Map[Moved] = {}
    for item in moved { shifts[f"{item.old}"] = item }
    var adjusted: List[InternedCompunit] = []
    for cu in cus {
      match shifts.get(f"{cu.offset}") {
        Ok(item) => { adjusted += [{...cu, offset: item.offset, size: item.size}] }
        Err(_) => { adjusted += [cu] }
      }
    }
    cus = adjusted
    var adjusted_tus: List[InternedTypeunit] = []
    for tu in tus {
      match shifts.get(f"{tu.offset}") {
        Ok(item) => { adjusted_tus += [{...tu, offset: item.offset}] }
        Err(_) => { adjusted_tus += [tu] }
      }
    }
    tus = adjusted_tus
  }
  if cus.is_empty() and tus.is_empty() { return Ok(b"") }
  let sorted_cus = cus |> sort-by .offset
  let sorted_tus = tus |> sort-by .offset

  var ht = [0 for _ in range(index.ht_size * 2)]
  let ht_mask = index.ht_size - 1
  for entry_id in index.order {
    let entry = index.entries[entry_id]
    let step = ((entry.gdb_hash * 17).word_and(ht_mask)).word_or(1)
    var slot = entry.gdb_hash.word_and(ht_mask)
    while ht[slot * 2] != 0 or ht[slot * 2 + 1] != 0 {
      slot = (slot + step).word_and(ht_mask)
    }
    ht[slot * 2] = entry.name_offset
    ht[slot * 2 + 1] = entry.type_vector_offset
  }

  var type_pool = [0 for _ in range(index.type_pool_size / 4)]
  let num_cus = sorted_cus.len()
  for unit_index, cu in sorted_cus {
    for occurrence in cu.names {
      let entry = index.entries[occurrence.entry]
      let at = entry.type_vector_offset / 4 + occurrence.idx
      type_pool[at] = occurrence.kind.word_shl(24).word_or(unit_index)
    }
  }
  for unit_index, tu in sorted_tus {
    let unit = num_cus + unit_index
    for occurrence in tu.names {
      let entry = index.entries[occurrence.entry]
      let at = entry.type_vector_offset / 4 + occurrence.idx
      type_pool[at] = occurrence.kind.word_shl(24).word_or(unit)
    }
  }
  for entry_id in index.order {
    let entry = index.entries[entry_id]
    let start = entry.type_vector_offset / 4
    let count = entry.count
    type_pool[start] = count
    if count > 1 {
      let values = type_pool[start + 1 .. start + 1 + count] |> sort()
      for position, value in values { type_pool[start + 1 + position] = value }
    }
  }

  var name_parts: List[Bytes] = []
  for entry_id in index.order {
    name_parts += [index.entries[entry_id].name, b"\0"]
  }
  let name_pool = bytes.concat(name_parts)

  var ranges_per_cu: List[List[dwarf.Range]] = []
  for cu in sorted_cus {
    let found = dwarf.address_ranges(sections, cu.offset)?
    ranges_per_cu += [[range for range in found if range.start != 0 and range.start != range.end]]
  }

  let has_tus = !sorted_tus.is_empty()
  let header_size = if has_tus { 28 } else { 24 }
  let cu_list_offset = header_size
  let cu_types_offset = cu_list_offset + sorted_cus.len() * 16
  let ranges_offset = cu_types_offset + sorted_tus.len() * 24
  var ranges_size = 0
  for ranges in ranges_per_cu { ranges_size += ranges.len() * 20 }
  let symtab_offset = ranges_offset + ranges_size
  let shortcut_offset = symtab_offset + index.ht_size * 8
  let const_pool_offset = shortcut_offset + (if has_tus { 8 } else { 0 })
  let total_size = const_pool_offset + index.type_pool_size + index.name_pool_size

  var parts: List[Bytes] = []
  var header_words: List[Int] = [if has_tus { 9 } else { 7 }, cu_list_offset, cu_types_offset, ranges_offset, symtab_offset]
  if has_tus { header_words += [shortcut_offset] }
  header_words += [const_pool_offset]
  parts += [u32_words(header_words)]

  var unit_parts: List[Bytes] = []
  for cu in sorted_cus {
    unit_parts += [w.word(cu.offset), w.word(cu.size)]
  }
  for tu in sorted_tus {
    unit_parts += [w.word(tu.offset), w.word(tu.type_die_offset), w.word(tu.signature)]
  }
  parts += [bytes.concat(unit_parts)]

  var range_parts: List[Bytes] = []
  for cu_index, ranges in ranges_per_cu {
    for range in ranges {
      range_parts += [w.word(range.start), w.word(range.end), (u32_words([cu_index]))]
    }
  }
  parts += [bytes.concat(range_parts)]
  parts += [u32_words(ht)]
  if has_tus { parts += [b"\0\0\0\0\0\0\0\0"] }
  parts += [u32_words(type_pool), name_pool]
  let result = bytes.concat(parts)
  if result.len() != total_size {
    return Err(failure.LinkError.Usage(message: "--gdb-index: inconsistent section size"))
  }
  let answer: Bytes? = result
  Ok(answer)
}
