##! Bounds-checked readers over DWARF debug sections. Every failure uses the donor's text.

use src.contracts.failure
use src.debug.words as w

## A value and the position just after it.
export type Step = {value: Int, next: Int}

## A byte string read from a section and the position just after its terminator.
export type Slice = {data: Bytes, next: Int}

## A relocated debug section offset: a value this input object adds to a section `shndx` at `offset`.
export type Reloc = {offset: Int, shndx: Int, value: Int}

## The failure the donor raises for a truncated debug section.
export pure truncated() -> failure.LinkError {
  failure.LinkError.Usage(message: "--gdb-index: truncated debug info")
}

## The bytes of a section at an offset, checked against the section's length.
export pure take(data: Bytes, at: Int, n: Int) -> Result[Bytes, failure.LinkError] {
  if at < 0 or n < 0 or at > data.len() or n > data.len() - at { return Err(truncated()) }
  Ok(data.slice(at, length: n))
}

## An unsigned little-endian field of 1, 2, 3, 4 or 8 bytes. An 8-byte field is the 64-bit word as a signed integer.
export pure uint(data: Bytes, at: Int, width: Int) -> Result[Step, failure.LinkError] {
  if at < 0 or width < 0 or at > data.len() or width > data.len() - at { return Err(truncated()) }
  if width == 1 {
    return Ok(Step(value: data.byte_at(at) ?? 0, next: at + 1))
  }
  if width == 2 or width == 4 or width == 8 {
    match bytes.unpack_le(data, width: width, offset: at) {
      Ok(value) => return Ok(Step(value: value, next: at + width))
      Err(_) => return Err(truncated())
    }
  }
  if width == 3 {
    let low = (data.byte_at(at) ?? 0).word_or((data.byte_at(at + 1) ?? 0).word_shl(8))
    let high = (data.byte_at(at + 2) ?? 0).word_shl(16)
    return Ok(Step(value: low.word_or(high), next: at + 3))
  }
  Err(failure.LinkError.Usage(message: "--gdb-index: truncated debug info"))
}

## An unsigned LEB128 value. Reads past the top bit are discarded, as the donor does.
export pure uleb(data: Bytes, at: Int) -> Result[Step, failure.LinkError] {
  var value = 0
  var position = at
  var shift = 0
  loop {
    let byte = data.byte_at(position)
    if byte == null { return Err(truncated()) }
    let octet = byte ?? 0
    position += 1
    if shift < 64 { value = value.word_or(octet.word_and(127).word_shl(shift)) }
    shift += 7
    if octet.word_and(128) == 0 { return Ok(Step(value: value, next: position)) }
  }
}

## A signed LEB128 value as a 64-bit word.
export pure sleb(data: Bytes, at: Int) -> Result[Step, failure.LinkError] {
  var value = 0
  var position = at
  var shift = 0
  loop {
    let byte = data.byte_at(position)
    if byte == null { return Err(truncated()) }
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

## A NUL-terminated byte string, excluding its terminator.
export pure cstr(data: Bytes, at: Int) -> Result[Slice, failure.LinkError] {
  if at < 0 or at > data.len() { return Err(truncated()) }
  let end = data.find(b"\0", start: at)
  if end == null { return Err(failure.LinkError.Usage(message: "--gdb-index: unterminated string in debug info")) }
  let stop = end ?? at
  Ok(Slice(data: data.slice(at, length: stop - at), next: stop + 1))
}

## The first relocation whose offset lies in [start, end), or null.
export pure find_relocation(relocations: List[Reloc], start: Int, end: Int) -> Reloc? {
  var low = 0
  var high = relocations.len()
  while low < high {
    let middle = (low + high) / 2
    if relocations[middle].offset < start { low = middle + 1 } else { high = middle }
  }
  if low < relocations.len() and relocations[low].offset < end { return relocations[low] }
  null
}

## The relocation's value when one covers the field, else the field's own value.
export pure relocated(relocations: List[Reloc], start: Int, end: Int, value: Int) -> Int {
  let found = find_relocation(relocations, start, end)
  if found == null { return value }
  (found ?? Reloc(offset: 0, shndx: 0, value: value)).value
}
