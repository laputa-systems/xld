##! String tables. Equal whole strings share one entry; suffixes are not shared.

use src.elf.names as elfn

## The table's bytes, and where each distinct non-empty name starts. The empty name is offset 0.
export type Table = {offsets: Map[Int], data: Bytes}

## Builds a table holding names in order of first appearance, each followed by a NUL, after a leading NUL.
export pure build(names: List[Str]) -> Table {
  var offsets: Map[Int] = {}
  var parts = [b"\0"]
  var size = 1
  for name in names {
    if name == "" or name in offsets { continue }
    let encoded = elfn.encode(name)
    offsets[name] = size
    parts += [encoded, b"\0"]
    size += encoded.len() + 1
  }
  Table(offsets: offsets, data: bytes.concat(parts))
}

## The offset of name, which must have been given to build; the empty name is 0.
export pure offset(table: Table, name: Str) -> Int {
  table.offsets.get(name) ?? 0
}
