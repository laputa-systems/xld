##! Decompresses a zlib stream (RFC 1950 around RFC 1951 DEFLATE), the format of an SHF_COMPRESSED section with
##! ch_type ELFCOMPRESS_ZLIB. Nothing in the stream is trusted: the output may not pass the size the caller expects, and
##! reading past the end of the input is a failure.

use src.codec.adler32
use src.contracts.failure

# Canonical Huffman code: how many codes have each length, and the symbols in code order.
type Table = {count: List[Int], symbol: List[Int]}

type Decoded = {value: Int, position: Int}

const MAX_BITS = 15
const LENGTH_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
const LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
const DISTANCE_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
const DISTANCE_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
const CODE_LENGTH_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

# The count bits from position, least significant first, read a word at a time. Bits past the end read as zero;
# the caller checks the end.
pure take(data: Bytes, position: Int, count: Int) -> Int {
  let byte = position / 8
  let shift = position % 8
  let need = shift + count
  let width = if need <= 8 { 1 } else if need <= 16 { 2 } else if need <= 32 { 4 } else { 8 }
  let mask = 1.word_shl(count) - 1
  if byte >= 0 and byte + width <= data.len() {
    (bytes.read_le(data, width, byte) ?? 0).word_shr(shift).word_and(mask)
  } else {
    var value = 0
    for index in range(width) {
      let at = byte + index
      let part = if at >= 0 and at < data.len() { data.byte_at(at) ?? 0 } else { 0 }
      value += part.word_shl(index * 8)
    }
    value.word_shr(shift).word_and(mask)
  }
}

# Builds the decoding table for code lengths, or null when the lengths over-subscribe the code space.
# symbol lists the nonzero-length symbols in canonical order (9 bits: a per-length comprehension, since a
# random-access write to a List copies it).
pure build(lengths: List[Int]) -> Table? {
  var count = [0 for _ in range(MAX_BITS + 1)]
  for length in lengths { count[length] += 1 }
  var left = 1
  for length in range(1, MAX_BITS + 1) {
    left = left * 2 - count[length]
    if left < 0 { return null }
  }
  var symbol: List[Int] = []
  for target in range(1, MAX_BITS + 1) {
    if count[target] > 0 {
      symbol += [index for index in range(lengths.len()) if lengths[index] == target]
    }
  }
  Table(count: count, symbol: symbol)
}

# Reads one symbol from at most 15 bits, or null when no code matches.
pure decode(data: Bytes, position: Int, table: Table) -> Decoded? {
  let peek = take(data, position, MAX_BITS)
  let counts = table.count
  let symbols = table.symbol
  var code = 0
  var first = 0
  var index = 0
  var found = -1
  var length = 0
  for step in range(1, MAX_BITS + 1) {
    if found < 0 {
      code = code * 2 + peek.word_shr(step - 1).word_and(1)
      let count = counts[step]
      if code - count < first {
        found = symbols[index + (code - first)]
        length = step
      } else {
        index += count
        first = (first + count) * 2
      }
    }
  }
  if found < 0 { null } else { Decoded(value: found, position: position + length) }
}

pure fixed_literals() -> List[Int] {
  [if index < 144 { 8 } else if index < 256 { 9 } else if index < 280 { 7 } else { 8 } for index in range(288)]
}

## Inflates the zlib stream in data, which must yield exactly size bytes. `name` only labels failures.
export pure zlib(name: Str, data: Bytes, size: Int) -> Result[Bytes, failure.LinkError] {
  if size < 0 or data.len() < 6 { return Err(failure.malformed(name, "a compressed section is truncated")) }
  let first = data.byte_at(0) ?? 0
  let second = data.byte_at(1) ?? 0
  if first.word_and(15) != 8 or first.word_shr(4) > 7 or (first * 256 + second) % 31 != 0 or second.word_and(32) != 0 {
    return Err(failure.malformed(name, "a compressed section is not a zlib stream"))
  }
  let end_bits = (data.len() - 4) * 8
  var out: List[Int] = []
  var position = 16
  var last = false
  var fixed: Table? = null
  while !last {
    last = take(data, position, 1) == 1
    let kind = take(data, position + 1, 2)
    position += 3
    if kind == 0 {
      position = (position + 7) / 8 * 8
      let length = take(data, position, 16)
      if take(data, position + 16, 16) != 65535 - length { return Err(failure.malformed(name, "a stored block has a bad length")) }
      position += 32
      if position + length * 8 > end_bits or out.len() + length > size { return Err(failure.malformed(name, "a compressed section is truncated or too long")) }
      let start = position / 8
      for index in range(length) { out += [data.byte_at(start + index) ?? 0] }
      position += length * 8
      continue
    }
    if kind == 3 { return Err(failure.malformed(name, "a compressed block has a reserved type")) }
    var literals: Table? = null
    var distances: Table? = null
    if kind == 1 {
      if fixed == null { fixed = build(fixed_literals()) }
      literals = fixed
      distances = build([5 for _ in range(30)])
    } else {
      let literal_count = take(data, position, 5) + 257
      let distance_count = take(data, position + 5, 5) + 1
      let code_count = take(data, position + 10, 4) + 4
      position += 14
      if literal_count > 286 or distance_count > 30 { return Err(failure.malformed(name, "a compressed block has too many codes")) }
      var order = [0 for _ in range(19)]
      for index in range(code_count) {
        order[CODE_LENGTH_ORDER[index]] = take(data, position, 3)
        position += 3
      }
      let lengths_table = build(order)
      if lengths_table == null { return Err(failure.malformed(name, "a compressed block has over-subscribed code lengths")) }
      var lengths: List[Int] = []
      let total = literal_count + distance_count
      while lengths.len() < total {
        let found = decode(data, position, lengths_table)
        if found == null or found.position > end_bits { return Err(failure.malformed(name, "a compressed block has a bad code length code")) }
        position = found.position
        let symbol = found.value
        if symbol < 16 {
          lengths += [symbol]
          continue
        }
        var repeat = 0
        var value = 0
        if symbol == 16 {
          if lengths.is_empty() { return Err(failure.malformed(name, "a compressed block repeats a missing length")) }
          value = lengths[lengths.len() - 1]
          repeat = 3 + take(data, position, 2)
          position += 2
        } else if symbol == 17 {
          repeat = 3 + take(data, position, 3)
          position += 3
        } else {
          repeat = 11 + take(data, position, 7)
          position += 7
        }
        if lengths.len() + repeat > total { return Err(failure.malformed(name, "a compressed block has too many lengths")) }
        for _ in range(repeat) { lengths += [value] }
      }
      if lengths[256] == 0 { return Err(failure.malformed(name, "a compressed block has no end code")) }
      literals = build(lengths[0..literal_count])
      distances = build(lengths[literal_count..])
      if literals == null or distances == null { return Err(failure.malformed(name, "a compressed block has over-subscribed codes")) }
    }
    if literals == null or distances == null { return Err(failure.malformed(name, "a compressed block has no codes")) }
    var done = false
    while !done {
      let found = decode(data, position, literals)
      if found == null or found.position > end_bits { return Err(failure.malformed(name, "a compressed block has a bad code")) }
      position = found.position
      let symbol = found.value
      if symbol < 256 {
        if out.len() >= size { return Err(failure.malformed(name, "a compressed section is longer than it says")) }
        out += [symbol]
      } else if symbol == 256 {
        done = true
      } else {
        let index = symbol - 257
        if index >= 29 { return Err(failure.malformed(name, "a compressed block has a bad length code")) }
        let length = LENGTH_BASE[index] + take(data, position, LENGTH_EXTRA[index])
        position += LENGTH_EXTRA[index]
        let far = decode(data, position, distances)
        if far == null or far.value >= 30 or far.position > end_bits { return Err(failure.malformed(name, "a compressed block has a bad distance code")) }
        position = far.position
        let distance = DISTANCE_BASE[far.value] + take(data, position, DISTANCE_EXTRA[far.value])
        position += DISTANCE_EXTRA[far.value]
        if distance > out.len() { return Err(failure.malformed(name, "a compressed block copies from outside the section")) }
        if out.len() + length > size { return Err(failure.malformed(name, "a compressed section is longer than it says")) }
        for _ in range(length) { out += [out[out.len() - distance]] }
      }
    }
  }
  if out.len() != size or position > end_bits { return Err(failure.malformed(name, "a compressed section is shorter than it says")) }
  let tail = (position + 7) / 8
  if tail + 4 != data.len() { return Err(failure.malformed(name, "a compressed section has trailing bytes")) }
  var checksum = 0
  for index in range(4) { checksum = checksum * 256 + (data.byte_at(tail + index) ?? 0) }
  match bytes.from_ints(out) {
    Ok(result) => {
      if checksum != adler32.compute(result) { return Err(failure.malformed(name, "a compressed section fails its checksum")) }
      Ok(result)
    }
    Err(_) => Err(failure.malformed(name, "a compressed section did not decode"))
  }
}
