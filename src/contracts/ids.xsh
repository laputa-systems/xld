##! Dense typed identifiers and checked byte ranges shared by every linker module.

## Index of an input file in command-line order.
export type FileId = {index: Int}
## Index of a section within the whole link.
export type SectionId = {index: Int}
## Index of a symbol within the whole link.
export type SymbolId = {index: Int}
## Index of an output chunk in layout order.
export type ChunkId = {index: Int}

## A rejected range or identifier.
export error RangeError = Negative(message: Str) | Overflow(message: Str) | OutOfBounds(message: Str)

## A half-open byte range inside a buffer of known size; constructed only by `byte_range`.
export type ByteRange = {offset: Int, size: Int}

const MAX_OFFSET = 9223372036854775807

## Builds a range, rejecting negative values, overflow of offset + size, and ranges past `limit`.
export pure byte_range(offset: Int, size: Int, limit: Int) -> Result[ByteRange, RangeError] {
  if offset < 0 or size < 0 or limit < 0 { return Err(RangeError.Negative("negative offset, size or limit")) }
  if size > MAX_OFFSET - offset { return Err(RangeError.Overflow("offset + size overflows")) }
  if offset + size > limit { return Err(RangeError.OutOfBounds("range ends past the buffer")) }
  Ok(ByteRange(offset: offset, size: size))
}

## Builds an identifier index below `count`.
export pure dense_index(index: Int, count: Int) -> Result[Int, RangeError] {
  if index < 0 or count < 0 { return Err(RangeError.Negative("negative index or count")) }
  if index >= count { return Err(RangeError.OutOfBounds("index not below count")) }
  Ok(index)
}
