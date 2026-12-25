##! Fixed-width little-endian fields and zero padding, shared by the writers in src/emit.

use src.contracts.failure

## Packs a nonnegative value into width bytes.
export pure field(value: Int, width: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.pack_le(value, width) {
    Ok(packed) => Ok(packed)
    Err(_) => Err(failure.LinkError.Limit(limit: "field", message: f"{value} does not fit in {width} bytes"))
  }
}

## Count zero bytes.
export pure padding(count: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.zero(count) {
    Ok(zeros) => Ok(zeros)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: f"cannot allocate {count} bytes"))
  }
}
