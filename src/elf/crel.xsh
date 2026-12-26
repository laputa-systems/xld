##! Decodes SHT_CREL relocation tables, the compact relocation encoding LLVM emits, into ordinary entries.
##! Donor: mold elf/input_files.rs CrelReader and decode_crel.

use src.contracts.failure
use src.contracts.object
use src.debug.words as w

# A value and the position just after it.
type Step = {value: Int, next: Int}

pure truncated(name: Str, section: Str) -> failure.LinkError {
  failure.malformed(name, f"CREL table {section} is truncated")
}

pure uleb(name: Str, section: Str, data: Bytes, at: Int) -> Result[Step, failure.LinkError] {
  if at < 0 or at >= data.len() { return Err(truncated(name, section)) }
  var value = 0
  var position = at
  var shift = 0
  loop {
    let byte = data.byte_at(position)
    if byte == null { return Err(truncated(name, section)) }
    let octet = byte ?? 0
    position += 1
    if shift < 64 { value = value.word_or(octet.word_and(127).word_shl(shift)) }
    shift += 7
    if octet.word_and(128) == 0 { return Ok(Step(value: value, next: position)) }
  }
}

pure sleb(name: Str, section: Str, data: Bytes, at: Int) -> Result[Step, failure.LinkError] {
  if at < 0 or at >= data.len() { return Err(truncated(name, section)) }
  var value = 0
  var position = at
  var shift = 0
  loop {
    let byte = data.byte_at(position)
    if byte == null { return Err(truncated(name, section)) }
    let octet = byte ?? 0
    position += 1
    if shift < 64 { value = value.word_or(octet.word_and(127).word_shl(shift)) }
    shift += 7
    if octet.word_and(128) == 0 {
      if shift < 64 {
        let missing = 64 - shift
        return Ok(Step(value: value.word_shl(missing).word_sar(missing), next: position))
      }
      return Ok(Step(value: value, next: position))
    }
  }
}

## The relocations of one SHT_CREL section. Offsets, symbols, types and addends accumulate as 64-bit words; the
## symbol number must name an entry of the object's symbol table and the offset must lie inside the target section.
export pure decode(name: Str, section: Str, data: Bytes, symbol_count: Int, target_size: Int) -> Result[List[object.Relocation], failure.LinkError] {
  let header = uleb(name, section, data, 0)?
  let is_rela = header.value.word_and(4) != 0
  let count = header.value.word_shr(3)
  let scale = header.value.word_and(3)
  let nflags = if is_rela { 3 } else { 2 }
  if count > data.len() { return Err(truncated(name, section)) }
  var position = header.next
  var offset = 0
  var kind = 0
  var symbol = 0
  var addend = 0
  var entries: List[object.Relocation] = []
  for index in range(count) {
    let byte = data.byte_at(position)
    if byte == null { return Err(truncated(name, section)) }
    let flags = byte ?? 0
    position += 1
    var delta = flags.word_shr(nflags)
    if flags.word_and(128) != 0 {
      let rest = uleb(name, section, data, position)?
      position = rest.next
      delta = rest.value.word_shl(7 - nflags).word_or(flags.word_and(127).word_shr(nflags))
    }
    offset = w.add(offset, delta.word_shl(scale))
    if flags.word_and(1) != 0 {
      let change = sleb(name, section, data, position)?
      position = change.next
      symbol = w.add(symbol, change.value)
    }
    if flags.word_and(2) != 0 {
      let change = sleb(name, section, data, position)?
      position = change.next
      kind = w.add(kind, change.value)
    }
    if is_rela and flags.word_and(4) != 0 {
      let change = sleb(name, section, data, position)?
      position = change.next
      addend = w.add(addend, change.value)
    }
    let target_symbol = symbol.word_and(4294967295)
    let relocation_kind = kind.word_and(4294967295)
    if target_symbol >= symbol_count { return Err(failure.malformed(name, f"relocation {index} names symbol {target_symbol}")) }
    if offset < 0 or offset > target_size { return Err(failure.malformed(name, f"relocation {index} lies outside its section")) }
    entries += [object.Relocation(offset: offset, kind: relocation_kind, symbol: target_symbol, addend: addend)]
  }
  Ok(entries)
}
