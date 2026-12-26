##! Fixed-width little-endian fields and 64-bit words, and zero padding, shared by the writers.

use src.contracts.failure

## Packs a nonnegative value into width bytes.
export pure field(value: Int, width: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.pack_le(value, width) {
    Ok(packed) => Ok(packed)
    Err(_) => Err(failure.LinkError.Limit(limit: "field", message: f"{value} does not fit in {width} bytes"))
  }
}

## Packs a 64-bit value as little-endian bytes, including one whose top bit is set.
export pure word(value: Int) -> Bytes {
  if value >= 0 { return bytes.pack_le(value, 8) ?? b"" }
  bytes.from_ints([
    value.word_and(255), value.word_shr(8).word_and(255), value.word_shr(16).word_and(255), value.word_shr(24).word_and(255),
    value.word_shr(32).word_and(255), value.word_shr(40).word_and(255), value.word_shr(48).word_and(255), value.word_shr(56).word_and(255),
  ]) ?? b""
}

## Count zero bytes.
export pure padding(count: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(count) {
    Ok(zeros) => Ok(zeros)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {count} bytes"))
  }
}
