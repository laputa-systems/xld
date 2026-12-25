##! Builds archive bytes for the reader's tests.

const MAGIC = "!<arch>\n"

pure padded(text: Str, width: Int) -> Str {
  text + (" ".repeat(width - text.byte_len()) ?? "")
}

## A 60-byte member header.
export pure header(name: Str, size: Str) -> Bytes {
  bytes.from_text(padded(name, 16) + padded("0", 12) + padded("0", 6) + padded("0", 6) + padded("644", 8) + padded(size, 10) + "`\n")
}

## A header, the contents and the pad byte after an odd size.
export pure member(name: Str, contents: Bytes) -> Bytes {
  let pad = if contents.len() % 2 == 1 { b"\n" } else { b"" }
  bytes.concat([header(name, f"{contents.len()}"), contents, pad])
}

## The whole archive from the given members.
export pure whole(parts: List[Bytes]) -> Bytes {
  bytes.concat([bytes.from_text(MAGIC)] + parts)
}

## The thin archive's magic with parts after it.
export pure thin(parts: List[Bytes]) -> Bytes {
  bytes.concat([b"!<thin>\n"] + parts)
}

## A big-endian integer.
export pure be(value: Int, width: Int) -> Bytes {
  bytes.pack_be(value, width: width)?
}

## A symbol index body: count, offsets, names. wide selects 8-byte integers.
export pure index_body(wide: Bool, entries: List[Int], names: List[Str]) -> Bytes {
  let width = if wide { 8 } else { 4 }
  var parts = [be(entries.len(), width)]
  for offset in entries { parts += [be(offset, width)] }
  for text in names { parts += [bytes.from_text(text + "\0")] }
  bytes.concat(parts)
}
