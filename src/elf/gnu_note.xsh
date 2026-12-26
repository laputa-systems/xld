##! Reads the GNU property descriptors of a note section's contents.

## One property: the GNU property type and its 32-bit value.
export type Entry = {key: Int, value: Int}

## The descriptor type of a GNU property note.
export const NT_GNU_PROPERTY_TYPE_0 = 5
const WORD_SIZE = 8

pure u32(data: Bytes, at: Int) -> Int {
  (data.byte_at(at) ?? 0) + (data.byte_at(at + 1) ?? 0) * 256 + (data.byte_at(at + 2) ?? 0) * 65536 + (data.byte_at(at + 3) ?? 0) * 16777216
}

pure align_to(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure clamp(value: Int, limit: Int) -> Int {
  if value > limit { limit } else { value }
}

pure add(entries: List[Entry], key: Int, value: Int) -> List[Entry] {
  var found = false
  var result: List[Entry] = []
  for entry in entries {
    if entry.key == key {
      result += [Entry(key: key, value: entry.value.word_or(value))]
      found = true
    } else {
      result += [entry]
    }
  }
  if !found { result += [Entry(key: key, value: value)] }
  result
}

## The descriptors in a note section's contents, in first-seen order, with repeated keys combined by OR.
export pure entries(data: Bytes) -> List[Entry] {
  var found: List[Entry] = []
  var at = 0
  while data.len() - at >= 12 {
    let namesz = u32(data, at)
    let descsz = u32(data, at + 4)
    let kind = u32(data, at + 8)
    at += 12
    let gnu = namesz == 4 and kind == NT_GNU_PROPERTY_TYPE_0 and (data.byte_at(at) ?? 0) == 71 and (data.byte_at(at + 1) ?? 0) == 78 and (data.byte_at(at + 2) ?? 0) == 85
    at = clamp(at + align_to(namesz, 4), data.len())
    let desc_end = clamp(at + descsz, data.len())
    if gnu {
      var cursor = at
      while desc_end - cursor >= 8 {
        let key = u32(data, cursor)
        let size = u32(data, cursor + 4)
        cursor += 8
        let value = if desc_end - cursor >= 4 { u32(data, cursor) } else { 0 }
        cursor = clamp(cursor + align_to(size, WORD_SIZE), desc_end)
        if size == 4 { found = add(found, key, value) }
      }
    }
    at = clamp(at + align_to(descsz, WORD_SIZE), data.len())
  }
  found
}
