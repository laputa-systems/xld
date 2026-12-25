##! XXH3-64, the hash the donor gives every public name. Ported from xxhash-rust's scalar code.
##! The seed is always zero here, as in the donor's `xxh3_64`.

use src.debug.words as w

const PRIME64_1 = -7046029288634856825
const PRIME64_2 = -4417276706812531889
const PRIME64_3 = 1609587929392839161
const PRIME64_4 = -8796714831421723037
const PRIME64_5 = 2870177450012600261
const PRIME32_1 = 2654435761
const PRIME32_2 = 2246822519
const PRIME32_3 = 3266489917
const AVALANCHE_MUL = 1609587791953885689
const STRONG_MUL = -6939452855193903323

const SECRET = b"\xb8\xfe\x6c\x39\x23\xa4\x4b\xbe\x7c\x01\x81\x2c\xf7\x21\xad\x1c\xde\xd4\x6d\xe9\x83\x90\x97\xdb\x72\x40\xa4\xa4\xb7\xb3\x67\x1f\xcb\x79\xe6\x4e\xcc\xc0\xe5\x78\x82\x5a\xd0\x7d\xcc\xff\x72\x21\xb8\x08\x46\x74\xf7\x43\x24\x8e\xe0\x35\x90\xe6\x81\x3a\x26\x4c\x3c\x28\x52\xbb\x91\xc3\x00\xcb\x88\xd0\x65\x8b\x1b\x53\x2e\xa3\x71\x64\x48\x97\xa2\x0d\xf9\x4e\x38\x19\xef\x46\xa9\xde\xac\xd8\xa8\xfa\x76\x3f\xe3\x9c\x34\x3f\xf9\xdc\xbb\xc7\xc7\x0b\x4f\x1d\x8a\x51\xe0\x4b\xcd\xb4\x59\x31\xc8\x9f\x7e\xc9\xd9\x78\x73\x64\xea\xc5\xac\x83\x34\xd3\xeb\xc3\xc5\x81\xa0\xff\xfa\x13\x63\xeb\x17\x0d\xdd\x51\xb7\xf0\xda\x49\xd3\x16\x55\x26\x29\xd4\x68\x9e\x2b\x16\xbe\x58\x7d\x47\xa1\xfc\x8f\xf8\xb8\xd1\x7a\xd0\x31\xce\x45\xcb\x3a\x8f\x95\x16\x04\x28\xaf\xd7\xfb\xca\xbb\x4b\x40\x7e"

pure u32_at(data: Bytes, offset: Int) -> Int {
  (bytes.unpack_le(data, width: 4, offset: offset) ?? 0).word_and(4294967295)
}

pure u64_at(data: Bytes, offset: Int) -> Int {
  bytes.unpack_le(data, width: 8, offset: offset) ?? 0
}

pure xorshift(value: Int, shift: Int) -> Int {
  value.word_xor(value.word_shr(shift))
}

pure avalanche(value: Int) -> Int {
  xorshift(w.mul(xorshift(value, 37), AVALANCHE_MUL), 32)
}

pure strong_avalanche(value: Int, length: Int) -> Int {
  var v = value.word_xor(w.rotate_left(value, 49)).word_xor(w.rotate_left(value, 24))
  v = w.mul(v, STRONG_MUL)
  v = v.word_xor(w.add(v.word_shr(35), length))
  xorshift(w.mul(v, STRONG_MUL), 28)
}

pure xxh64_avalanche(value: Int) -> Int {
  var v = value.word_xor(value.word_shr(33))
  v = w.mul(v, PRIME64_2)
  v = v.word_xor(v.word_shr(29))
  v = w.mul(v, PRIME64_3)
  v.word_xor(v.word_shr(32))
}

pure mix16(input: Bytes, input_at: Int, secret: Bytes, secret_at: Int, seed: Int) -> Int {
  let low = u64_at(input, input_at).word_xor(w.add(u64_at(secret, secret_at), seed))
  let high = u64_at(input, input_at + 8).word_xor(w.sub(u64_at(secret, secret_at + 8), seed))
  w.mul_fold(low, high)
}

pure short_1to3(input: Bytes, salt: Bytes) -> Int {
  let length = input.len()
  let c1 = (input.byte_at(0) ?? 0).word_shl(16)
  let c2 = (input.byte_at(length.word_shr(1)) ?? 0).word_shl(24)
  let c3 = input.byte_at(length - 1) ?? 0
  let combo = c1.word_or(c2).word_or(c3).word_or(length.word_shl(8))
  let flip = (u32_at(salt, 0).word_xor(u32_at(salt, 4))).word_and(4294967295)
  xxh64_avalanche(combo.word_xor(flip))
}

pure swap32(text: Int) -> Int {
  let a = text.word_and(255).word_shl(24)
  let b = text.word_and(65280).word_shl(8)
  let c = text.word_shr(8).word_and(65280)
  let d = text.word_shr(24).word_and(255)
  a.word_or(b).word_or(c).word_or(d)
}

pure short_4to8(input: Bytes, seed: Int, salt: Bytes) -> Int {
  let seed = seed.word_xor(swap32(seed.word_and(4294967295)).word_shl(32))
  let length = input.len()
  let input1 = u32_at(input, 0)
  let input2 = u32_at(input, length - 4)
  let flip = w.sub(u64_at(salt, 8).word_xor(u64_at(salt, 16)), seed)
  let input64 = w.add(input2, input1.word_shl(32))
  strong_avalanche(input64.word_xor(flip), length)
}

pure short_9to16(input: Bytes, seed: Int, salt: Bytes) -> Int {
  let length = input.len()
  let flip1 = w.add(u64_at(salt, 24).word_xor(u64_at(salt, 32)), seed)
  let flip2 = w.sub(u64_at(salt, 40).word_xor(u64_at(salt, 48)), seed)
  let input_lo = u64_at(input, 0).word_xor(flip1)
  let input_hi = u64_at(input, length - 8).word_xor(flip2)
  let acc = w.add(w.add(w.add(length, w.swap_bytes(input_lo)), input_hi), w.mul_fold(input_lo, input_hi))
  avalanche(acc)
}

pure short_0to16(input: Bytes, seed: Int, salt: Bytes) -> Int {
  let length = input.len()
  if length > 8 { return short_9to16(input, seed, salt) }
  if length >= 4 { return short_4to8(input, seed, salt) }
  if length > 0 { return short_1to3(input, salt) }
  xxh64_avalanche(seed.word_xor(u64_at(salt, 56).word_xor(u64_at(salt, 64))))
}

pure medium_7to128(input: Bytes, seed: Int, salt: Bytes) -> Int {
  let length = input.len()
  var acc = w.mul(length, PRIME64_1)
  if length > 32 {
    if length > 64 {
      if length > 96 {
        acc = w.add(acc, mix16(input, 48, salt, 96, seed))
        acc = w.add(acc, mix16(input, length - 64, salt, 112, seed))
      }
      acc = w.add(acc, mix16(input, 32, salt, 64, seed))
      acc = w.add(acc, mix16(input, length - 48, salt, 80, seed))
    }
    acc = w.add(acc, mix16(input, 16, salt, 32, seed))
    acc = w.add(acc, mix16(input, length - 32, salt, 48, seed))
  }
  acc = w.add(acc, mix16(input, 0, salt, 0, seed))
  acc = w.add(acc, mix16(input, length - 16, salt, 16, seed))
  avalanche(acc)
}

pure medium_129to240(input: Bytes, seed: Int, salt: Bytes) -> Int {
  let length = input.len()
  var acc = w.mul(length, PRIME64_1)
  let rounds = length / 16
  for index in range(8) {
    acc = w.add(acc, mix16(input, 16 * index, salt, 16 * index, seed))
  }
  acc = avalanche(acc)
  for index in range(8, rounds) {
    acc = w.add(acc, mix16(input, 16 * index, salt, 16 * (index - 8) + 3, seed))
  }
  acc = w.add(acc, mix16(input, length - 16, salt, 136 - 17, seed))
  avalanche(acc)
}

pure accumulate_512(acc: List[Int], input: Bytes, input_at: Int, salt: Bytes, salt_at: Int) -> List[Int] {
  var out = acc
  for index in range(8) {
    let data_val = u64_at(input, input_at + index * 8)
    let data_key = data_val.word_xor(u64_at(salt, salt_at + index * 8))
    let low = data_key.word_and(4294967295)
    let high = data_key.word_shr(32)
    let other = index.word_xor(1)
    out[other] = w.add(out[other], data_val)
    out[index] = w.add(out[index], w.mul(low, high))
  }
  out
}

pure scratch_loop(acc: List[Int], input: Bytes, input_at: Int, salt: Bytes, stripes: Int) -> List[Int] {
  var out = acc
  for index in range(stripes) {
    out = accumulate_512(out, input, input_at + index * 64, salt, index * 8)
  }
  out
}

pure scramble(acc: List[Int], salt: Bytes, salt_at: Int) -> List[Int] {
  var out = acc
  for index in range(8) {
    let key = u64_at(salt, salt_at + index * 8)
    out[index] = w.mul(xorshift(out[index], 47).word_xor(key), PRIME32_1)
  }
  out
}

pure long_loop(acc: List[Int], input: Bytes, salt: Bytes) -> List[Int] {
  let stripes = (salt.len() - 64) / 8
  let block_len = 64 * stripes
  let blocks = (input.len() - 1) / block_len
  var out = acc
  for index in range(blocks) {
    out = scratch_loop(out, input, index * block_len, salt, stripes)
    out = scramble(out, salt, salt.len() - 64)
  }
  let last_stripes = ((input.len() - 1) - block_len * blocks) / 64
  out = scratch_loop(out, input, blocks * block_len, salt, last_stripes)
  accumulate_512(out, input, input.len() - 64, salt, salt.len() - 64 - 7)
}

pure merge_accs(acc: List[Int], salt: Bytes, seed: Int) -> Int {
  var result = seed
  for index in range(4) {
    let at = 11 + index * 16
    result = w.add(result, w.mul_fold(acc[index * 2].word_xor(u64_at(salt, at)), acc[index * 2 + 1].word_xor(u64_at(salt, at + 8))))
  }
  avalanche(result)
}

pure long_hash(input: Bytes) -> Int {
  var acc = [PRIME32_3, PRIME64_1, PRIME64_2, PRIME64_3, PRIME64_4, PRIME32_2, PRIME64_5, PRIME32_1]
  acc = long_loop(acc, input, SECRET)
  merge_accs(acc, SECRET, w.mul(input.len(), PRIME64_1))
}

## The XXH3-64 hash of a byte string with seed zero.
export pure of(input: Bytes) -> Int {
  let length = input.len()
  if length <= 16 { return short_0to16(input, 0, SECRET) }
  if length <= 128 { return medium_7to128(input, 0, SECRET) }
  if length <= 240 { return medium_129to240(input, 0, SECRET) }
  long_hash(input)
}
