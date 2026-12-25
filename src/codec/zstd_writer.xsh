##! Writes zstd frames (RFC 8878) whose blocks are raw or RLE. Both block kinds are valid zstd;
##! a raw block is larger than its input by the frame and block headers.

use src.contracts.failure

const BLOCK_SIZE = 65536
const MAGIC = [40, 181, 47, 253]

pure little(value: Int, width: Int) -> List[Int] {
  [value.word_shr(index * 8).word_and(255) for index in range(width)]
}

pure frame_header(size: Int) -> List[Int] {
  # Single_Segment_flag is set, so the frame carries the content size and no window descriptor.
  if size < 256 {
    [32] + little(size, 1)
  } else if size <= 65791 {
    [96] + little(size - 256, 2)
  } else if size <= 4294967295 {
    [160] + little(size, 4)
  } else {
    [224] + little(size, 8)
  }
}

## Compresses data into one zstd frame. level is accepted for the command line's levels; the
## raw and RLE blocks do not depend on it.
export pure compress(level: Int, data: Bytes) -> Result[Bytes, failure.LinkError] {
  let n = data.len()
  var out: List[Int] = []
  out += MAGIC
  out += frame_header(n)
  if n == 0 {
    out += little(1, 3)
  } else {
    var position = 0
    while position < n {
      let remaining = n - position
      let length = if remaining > BLOCK_SIZE { BLOCK_SIZE } else { remaining }
      let last = position + length >= n
      let first = data.byte_at(position) ?? 0
      var same = true
      var index = 1
      while index < length {
        if (data.byte_at(position + index) ?? 0) != first {
          same = false
          break
        }
        index += 1
      }
      let header = (if last { 1 } else { 0 }) + (if same { 2 } else { 0 }) + length.word_shl(3)
      out += little(header, 3)
      if same {
        out += [first]
      } else {
        var at = 0
        while at < length {
          out += [data.byte_at(position + at) ?? 0]
          at += 1
        }
      }
      position += length
    }
  }
  match bytes.from_ints(out) {
    Ok(result) => Ok(result)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: "the compressed stream does not fit in bytes"))
  }
}
