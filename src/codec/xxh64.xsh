##! XXH64, the checksum zstd frames use (RFC 8878). The low 32 bits are the frame trailer.

# Prime constants as signed 64-bit words.
const P1 = -7046029288634856825
const P2 = -4417276706812531889
const P3 = 1609587929392839161
const P4 = -8796714831421723037
const P5 = 2870177450012600261
const LOW = 4294967295

type Pair = {low: Int, high: Int}

pure low32(value: Int) -> Int {
  value.word_and(LOW)
}

pure high32(value: Int) -> Int {
  value.word_shr(32).word_and(LOW)
}

# The low and high halves of the product of two unsigned 32-bit values.
pure multiply32(left: Int, right: Int) -> Pair {
  let a0 = left.word_and(65535)
  let a1 = left.word_shr(16).word_and(65535)
  let b0 = right.word_and(65535)
  let b1 = right.word_shr(16).word_and(65535)
  let first = a0 * b0
  let middle = a0 * b1 + a1 * b0
  let last = a1 * b1
  let combined = first + middle.word_and(65535).word_shl(16)
  let low = combined.word_and(LOW)
  let carry = combined.word_shr(32)
  let high = (last + middle.word_shr(16) + carry).word_and(LOW)
  Pair(low: low, high: high)
}

pure multiply(left: Int, right: Int) -> Int {
  let main = multiply32(low32(left), low32(right))
  let cross_left = multiply32(low32(left), high32(right)).low
  let cross_right = multiply32(high32(left), low32(right)).low
  let cross = (cross_left + cross_right).word_and(LOW)
  let high = (main.high + cross).word_and(LOW)
  high.word_shl(32).word_or(main.low)
}

pure add(left: Int, right: Int) -> Int {
  let sum = low32(left) + low32(right)
  let low = sum.word_and(LOW)
  let carry = sum.word_shr(32)
  let high = (high32(left) + high32(right) + carry).word_and(LOW)
  high.word_shl(32).word_or(low)
}

pure rotate(value: Int, amount: Int) -> Int {
  value.word_shl(amount).word_or(value.word_shr(64 - amount))
}

pure round(state: Int, lane: Int) -> Int {
  multiply(rotate(add(state, multiply(lane, P2)), 31), P1)
}

pure read64(data: Bytes, at: Int) -> Int {
  var value = 0
  var shift = 0
  for index in range(8) {
    value = value.word_or((data.byte_at(at + index) ?? 0).word_shl(shift))
    shift += 8
  }
  value
}

pure read32(data: Bytes, at: Int) -> Int {
  (data.byte_at(at) ?? 0).word_or((data.byte_at(at + 1) ?? 0).word_shl(8)).word_or((data.byte_at(at + 2) ?? 0).word_shl(16)).word_or((data.byte_at(at + 3) ?? 0).word_shl(24))
}

## The XXH64 hash of data with seed zero, as a 64-bit word.
export pure compute(data: Bytes) -> Int {
  let length = data.len()
  var at = 0
  var hash = 0
  if length >= 32 {
    var v1 = add(add(0, P1), P2)
    var v2 = add(0, P2)
    var v3 = 0
    var v4 = add(0, -P1)
    while at + 32 <= length {
      v1 = round(v1, read64(data, at))
      v2 = round(v2, read64(data, at + 8))
      v3 = round(v3, read64(data, at + 16))
      v4 = round(v4, read64(data, at + 24))
      at += 32
    }
    hash = add(add(add(rotate(v1, 1), rotate(v2, 7)), rotate(v3, 12)), rotate(v4, 18))
    hash = add(multiply(hash.word_xor(round(0, v1)), P1), P4)
    hash = add(multiply(hash.word_xor(round(0, v2)), P1), P4)
    hash = add(multiply(hash.word_xor(round(0, v3)), P1), P4)
    hash = add(multiply(hash.word_xor(round(0, v4)), P1), P4)
  } else {
    hash = add(0, P5)
  }
  hash = add(hash, length)
  while at + 8 <= length {
    let lane = round(0, read64(data, at))
    hash = add(multiply(rotate(hash.word_xor(lane), 27), P1), P4)
    at += 8
  }
  if at + 4 <= length {
    hash = add(multiply(rotate(hash.word_xor(multiply(read32(data, at), P1)), 23), P2), P3)
    at += 4
  }
  while at < length {
    let byte = data.byte_at(at) ?? 0
    hash = multiply(rotate(hash.word_xor(multiply(byte, P5)), 11), P1)
    at += 1
  }
  hash = multiply(hash.word_xor(hash.word_shr(33)), P2)
  hash = multiply(hash.word_xor(hash.word_shr(29)), P3)
  hash.word_xor(hash.word_shr(32))
}
