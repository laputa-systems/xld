##! Little-endian field access. A field outside its buffer is LinkError.Malformed naming the input.

use src.contracts.failure

pure outside(input: Str, at: Int) -> failure.LinkError {
  failure.malformed(input, f"a field at offset {at} lies outside its data")
}

## Reads an unsigned 16-bit field.
export pure u16(input: Str, data: Bytes, at: Int) -> Result[Int, failure.LinkError] {
  if at < 0 or at >= data.len() or data.len() - at < 2 { Err(outside(input, at)) } else { Ok(bytes.unpack_le(data, width: 2, offset: at) ?? 0) }
}

## Reads an unsigned 32-bit field.
export pure u32(input: Str, data: Bytes, at: Int) -> Result[Int, failure.LinkError] {
  if at < 0 or at >= data.len() or data.len() - at < 4 { Err(outside(input, at)) } else { Ok(bytes.unpack_le(data, width: 4, offset: at) ?? 0) }
}

## Reads a 64-bit field as a signed word. Offsets and sizes at or above 2^63 come back negative; reject them.
export pure u64(input: Str, data: Bytes, at: Int) -> Result[Int, failure.LinkError] {
  if at < 0 or at >= data.len() or data.len() - at < 8 { Err(outside(input, at)) } else { Ok(bytes.unpack_le(data, width: 8, offset: at) ?? 0) }
}
