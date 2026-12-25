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
  # Every byte is masked to 0..255, so bytes.from_ints cannot fail.
  bytes.from_ints([value.word_shr(index * 8).word_and(255) for index in range(8)]) ?? b""
}

## Count zero bytes.
export pure padding(count: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(count) {
    Ok(zeros) => Ok(zeros)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {count} bytes"))
  }
}
