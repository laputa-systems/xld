##! Wrapping 64-bit word arithmetic for the hashes of the debug index. XSH integers trap on overflow, so the
##! multiplications and additions that the hash algorithms wrap are done here.

## A wrapping 64-bit sum.
export pure add(a: Int, b: Int) -> Int {
  let low = a.word_and(4294967295) + b.word_and(4294967295)
  let carry = low.word_shr(32)
  let high = a.word_shr(32) + b.word_shr(32) + carry
  low.word_and(4294967295).word_or(high.word_and(4294967295).word_shl(32))
}

## A wrapping 64-bit difference. Expands the nested add of add(a, add(~b, 1)) inline.
export pure sub(a: Int, b: Int) -> Int {
  let neg = b.word_xor(-1)
  let first_low = neg.word_and(4294967295) + 1
  let first_high = neg.word_shr(32) + first_low.word_shr(32)
  let c = first_low.word_and(4294967295).word_or(first_high.word_and(4294967295).word_shl(32))
  let low = a.word_and(4294967295) + c.word_and(4294967295)
  let high = a.word_shr(32) + c.word_shr(32) + low.word_shr(32)
  low.word_and(4294967295).word_or(high.word_and(4294967295).word_shl(32))
}

## A wrapping 64-bit product.
export pure mul(a: Int, b: Int) -> Int {
  let a0 = a.word_and(65535)
  let a1 = a.word_shr(16).word_and(65535)
  let a2 = a.word_shr(32).word_and(65535)
  let a3 = a.word_shr(48).word_and(65535)
  let b0 = b.word_and(65535)
  let b1 = b.word_shr(16).word_and(65535)
  let b2 = b.word_shr(32).word_and(65535)
  let b3 = b.word_shr(48).word_and(65535)
  let c0 = a0 * b0
  let c1 = a0 * b1 + a1 * b0
  let c2 = a0 * b2 + a1 * b1 + a2 * b0
  let c3 = a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0
  let r1 = c1 + c0.word_shr(16)
  let r2 = c2 + r1.word_shr(16)
  let r3 = c3 + r2.word_shr(16)
  c0.word_and(65535).word_or(r1.word_and(65535).word_shl(16)).word_or(r2.word_and(65535).word_shl(32)).word_or(r3.word_and(65535).word_shl(48))
}

## The low and high halves of the 128-bit product of two words.
export type Wide = {low: Int, high: Int}

## The 128-bit product of two words.
export pure mul_wide(a: Int, b: Int) -> Wide {
  let a0 = a.word_and(65535)
  let a1 = a.word_shr(16).word_and(65535)
  let a2 = a.word_shr(32).word_and(65535)
  let a3 = a.word_shr(48).word_and(65535)
  let b0 = b.word_and(65535)
  let b1 = b.word_shr(16).word_and(65535)
  let b2 = b.word_shr(32).word_and(65535)
  let b3 = b.word_shr(48).word_and(65535)
  let c0 = a0 * b0
  let c1 = a0 * b1 + a1 * b0
  let c2 = a0 * b2 + a1 * b1 + a2 * b0
  let c3 = a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0
  let c4 = a1 * b3 + a2 * b2 + a3 * b1
  let c5 = a2 * b3 + a3 * b2
  let c6 = a3 * b3
  let t1 = c1 + c0.word_shr(16)
  let t2 = c2 + t1.word_shr(16)
  let t3 = c3 + t2.word_shr(16)
  let t4 = c4 + t3.word_shr(16)
  let t5 = c5 + t4.word_shr(16)
  let t6 = c6 + t5.word_shr(16)
  let low = c0.word_and(65535).word_or(t1.word_and(65535).word_shl(16)).word_or(t2.word_and(65535).word_shl(32)).word_or(t3.word_and(65535).word_shl(48))
  let high = t4.word_and(65535).word_or(t5.word_and(65535).word_shl(16)).word_or(t6.word_and(65535).word_shl(32)).word_or(t6.word_shr(16).word_shl(48))
  {low: low, high: high}
}

## The XOR of the two halves of the 128-bit product of two words, computed without a Wide record.
export pure mul_fold(a: Int, b: Int) -> Int {
  let a0 = a.word_and(65535)
  let a1 = a.word_shr(16).word_and(65535)
  let a2 = a.word_shr(32).word_and(65535)
  let a3 = a.word_shr(48).word_and(65535)
  let b0 = b.word_and(65535)
  let b1 = b.word_shr(16).word_and(65535)
  let b2 = b.word_shr(32).word_and(65535)
  let b3 = b.word_shr(48).word_and(65535)
  let c0 = a0 * b0
  let c1 = a0 * b1 + a1 * b0
  let c2 = a0 * b2 + a1 * b1 + a2 * b0
  let c3 = a0 * b3 + a1 * b2 + a2 * b1 + a3 * b0
  let c4 = a1 * b3 + a2 * b2 + a3 * b1
  let c5 = a2 * b3 + a3 * b2
  let c6 = a3 * b3
  let t1 = c1 + c0.word_shr(16)
  let t2 = c2 + t1.word_shr(16)
  let t3 = c3 + t2.word_shr(16)
  let t4 = c4 + t3.word_shr(16)
  let t5 = c5 + t4.word_shr(16)
  let t6 = c6 + t5.word_shr(16)
  let low = c0.word_and(65535).word_or(t1.word_and(65535).word_shl(16)).word_or(t2.word_and(65535).word_shl(32)).word_or(t3.word_and(65535).word_shl(48))
  let high = t4.word_and(65535).word_or(t5.word_and(65535).word_shl(16)).word_or(t6.word_and(65535).word_shl(32)).word_or(t6.word_shr(16).word_shl(48))
  low.word_xor(high)
}

## A left rotation of a word by n bits, 0 < n < 64.
export pure rotate_left(value: Int, n: Int) -> Int {
  value.word_shl(n).word_or(value.word_shr(64 - n))
}

## The number of leading zero bits of a word.
export pure leading_zeros(value: Int) -> Int {
  var count = 0
  var rest = value
  while count < 64 and rest.word_shr(63) == 0 {
    count += 1
    rest = rest.word_shl(1)
  }
  count
}

## The bytes of a word in reverse order.
export pure swap_bytes(value: Int) -> Int {
  var result = 0
  for index in range(8) {
    result = result.word_shl(8).word_or(value.word_shr(index * 8).word_and(255))
  }
  result
}

## The bytes of a 64-bit word in little-endian order.
export pure word(value: Int) -> Bytes {
  bytes.from_ints([value.word_shr(index * 8).word_and(255) for index in range(8)]) ?? b""
}

## A 64-bit constant from two 32-bit halves.
export pure words(high: Int, low: Int) -> Int {
  high.word_shl(32).word_or(low)
}

const HEX_DIGITS = "0123456789abcdef"

## A value in the donor's {:#x} spelling.
export pure hex(value: Int) -> Str {
  if value == 0 { return "0x0" }
  var digits = ""
  var rest = value
  var count = 0
  while count < 16 and rest != 0 {
    let digit = rest.word_and(15)
    digits = HEX_DIGITS.byte_slice(digit, length: 1) + digits
    rest = rest.word_shr(4)
    count += 1
  }
  "0x" + digits
}
