##! Writes zlib streams (RFC 1950 around RFC 1951 DEFLATE) for compressed debug sections.
##!
##! Level 0 writes stored blocks. Every other level writes one fixed-Huffman block whose matches
##! come from a hash-chain finder; the level only widens the chain it searches.

use src.codec.adler32
use src.contracts.failure

const LENGTH_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
const LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
const DISTANCE_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
const DISTANCE_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
const HASH_SIZE = 32768
const WINDOW = 32768
const MOST_MATCH = 258

pure reverse(value: Int, width: Int) -> Int {
  var result = 0
  var shift = 0
  while shift < width {
    result = result * 2 + value.word_shr(shift).word_and(1)
    shift += 1
  }
  result
}

# The fixed Huffman code of each literal/length symbol, ready to write least significant bit first.
pure fixed_codes() -> List[Int] {
  var codes: List[Int] = []
  for symbol in range(288) {
    let code = if symbol < 144 { 48 + symbol } else if symbol < 256 { 400 + symbol - 144 } else if symbol < 280 { symbol - 256 } else { 192 + symbol - 280 }
    let width = if symbol < 144 { 8 } else if symbol < 256 { 9 } else if symbol < 280 { 7 } else { 8 }
    codes += [reverse(code, width)]
  }
  codes
}

pure fixed_widths() -> List[Int] {
  [if symbol < 144 { 8 } else if symbol < 256 { 9 } else if symbol < 280 { 7 } else { 8 } for symbol in range(288)]
}

pure zlib_flag(level: Int) -> Int {
  let flevel = if level < 2 { 0 } else if level < 6 { 1 } else if level == 6 { 2 } else { 3 }
  let value = flevel * 64
  let remainder = (120 * 256 + value) % 31
  value + (if remainder == 0 { 0 } else { 31 - remainder })
}

pure emit_stored(data: Bytes) -> List[Int] {
  var out: List[Int] = []
  let n = data.len()
  if n == 0 {
    out += [1, 0, 0, 255, 255]
    return out
  }
  var position = 0
  while position < n {
    let remaining = n - position
    let length = if remaining > 65535 { 65535 } else { remaining }
    let last = position + length >= n
    out += [if last { 1 } else { 0 }, length.word_and(255), length.word_shr(8), (65535 - length).word_and(255), (65535 - length).word_shr(8)]
    var index = 0
    while index < length {
      out += [data.byte_at(position + index) ?? 0]
      index += 1
    }
    position += length
  }
  out
}

# One fixed-Huffman block: BFINAL is set and BTYPE is 01.
pure emit_fixed(data: Bytes, level: Int) -> List[Int] {
  let n = data.len()
  let codes = fixed_codes()
  let widths = fixed_widths()
  let distance_codes = [reverse(index, 5) for index in range(30)]
  var length_index = [0 for _ in range(259)]
  for index in range(29) {
    let base = LENGTH_BASE[index]
    let stop = if index == 28 { 259 } else { LENGTH_BASE[index + 1] }
    var length = base
    while length < stop and length <= 258 {
      length_index[length] = index
      length += 1
    }
  }
  var distance_index = [0 for _ in range(WINDOW + 1)]
  for index in range(30) {
    let base = DISTANCE_BASE[index]
    let stop = if index == 29 { WINDOW + 1 } else { DISTANCE_BASE[index + 1] }
    var distance = base
    while distance < stop {
      distance_index[distance] = index
      distance += 1
    }
  }
  let chain = if level <= 1 { 4 } else if level <= 3 { 16 } else if level <= 6 { 64 } else { 256 }
  let nice = if level <= 1 { 32 } else if level <= 3 { 64 } else if level <= 6 { 128 } else { 258 }
  var head = [-1 for _ in range(HASH_SIZE)]
  var previous = [-1 for _ in range(n)]
  var out: List[Int] = []
  var acc = 3
  var nbits = 3
  var position = 0
  while position < n {
    var match_length = 0
    var match_distance = 0
    if position + 2 < n {
      let b0 = data.byte_at(position) ?? 0
      let b1 = data.byte_at(position + 1) ?? 0
      let b2 = data.byte_at(position + 2) ?? 0
      let hash = ((b0 * 31 + b1) * 31 + b2).word_and(HASH_SIZE - 1)
      var candidate = head[hash]
      previous[position] = candidate
      head[hash] = position
      let most = if n - position < MOST_MATCH { n - position } else { MOST_MATCH }
      var steps = 0
      while candidate >= 0 and steps < chain and position - candidate <= WINDOW {
        let likely = match_length == 0 or (match_length < most and (data.byte_at(candidate + match_length) ?? 0) == (data.byte_at(position + match_length) ?? 0))
        if likely {
          var length = 0
          while length < most and (data.byte_at(candidate + length) ?? 0) == (data.byte_at(position + length) ?? 0) {
            length += 1
          }
          if length > match_length {
            match_length = length
            match_distance = position - candidate
          }
          if match_length >= nice or match_length == most { break }
        }
        candidate = previous[candidate]
        steps += 1
      }
    }
    if match_length >= 3 {
      let li = length_index[match_length]
      let symbol = 257 + li
      acc = acc.word_or(codes[symbol].word_shl(nbits))
      nbits += widths[symbol]
      while nbits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        nbits -= 8
      }
      let length_extra = LENGTH_EXTRA[li]
      if length_extra > 0 {
        acc = acc.word_or((match_length - LENGTH_BASE[li]).word_shl(nbits))
        nbits += length_extra
        while nbits >= 8 {
          out += [acc.word_and(255)]
          acc = acc.word_shr(8)
          nbits -= 8
        }
      }
      let di = distance_index[match_distance]
      acc = acc.word_or(distance_codes[di].word_shl(nbits))
      nbits += 5
      while nbits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        nbits -= 8
      }
      let distance_extra = DISTANCE_EXTRA[di]
      if distance_extra > 0 {
        acc = acc.word_or((match_distance - DISTANCE_BASE[di]).word_shl(nbits))
        nbits += distance_extra
        while nbits >= 8 {
          out += [acc.word_and(255)]
          acc = acc.word_shr(8)
          nbits -= 8
        }
      }
      var offset = 1
      while offset < match_length {
        let at = position + offset
        if at + 2 < n {
          let x0 = data.byte_at(at) ?? 0
          let x1 = data.byte_at(at + 1) ?? 0
          let x2 = data.byte_at(at + 2) ?? 0
          let hash = ((x0 * 31 + x1) * 31 + x2).word_and(HASH_SIZE - 1)
          previous[at] = head[hash]
          head[hash] = at
        }
        offset += 1
      }
      position += match_length
    } else {
      let symbol = data.byte_at(position) ?? 0
      acc = acc.word_or(codes[symbol].word_shl(nbits))
      nbits += widths[symbol]
      while nbits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        nbits -= 8
      }
      position += 1
    }
  }
  # End of block: symbol 256 has the seven-bit code 0.
  nbits += 7
  while nbits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    nbits -= 8
  }
  if nbits > 0 { out += [acc.word_and(255)] }
  out
}

## Compresses data into a zlib stream at the given level (0 to 9).
export pure zlib(level: Int, data: Bytes) -> Result[Bytes, failure.LinkError] {
  let chosen = if level < 0 { 0 } else if level > 9 { 9 } else { level }
  var out: List[Int] = []
  out += [120, zlib_flag(chosen)]
  if chosen == 0 {
    out += emit_stored(data)
  } else {
    out += emit_fixed(data, chosen)
  }
  let checksum = adler32.compute(data)
  out += [checksum.word_shr(24).word_and(255), checksum.word_shr(16).word_and(255), checksum.word_shr(8).word_and(255), checksum.word_and(255)]
  match bytes.from_ints(out) {
    Ok(result) => Ok(result)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: "the compressed stream does not fit in bytes"))
  }
}
