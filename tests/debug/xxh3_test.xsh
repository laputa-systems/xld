use src.debug.words as w
use src.debug.xxh3

type Vector = {text: Str, hash: Str}

test wrapping_word_arithmetic {
  let max = 9223372036854775807
  let min = (0 - max) - 1
  assert w.add(max, 1) == min
  assert w.add(min, 0 - 1) == max
  assert w.add(4294967295, 1) == 4294967296
  assert w.add(min, min) == 0
  assert w.sub(1, 2) == 0 - 1
  assert w.sub(min, 1) == max
  assert w.mul(4294967296, 4294967296) == 0
  assert w.mul(0 - 1, 0 - 1) == 1
  assert w.mul(0 - 1, 123456789) == 0 - 123456789
  assert w.mul(3037000499, 3037000499) == 9223372030926249001
  let half = w.words(2147483648, 0)
  assert half == 1.word_shl(63)
  let doubled = w.mul_wide(half, 2)
  assert doubled.low == 0
  assert doubled.high == 1
  let square = w.mul_wide(0 - 1, 0 - 1)
  assert square.low == 1 and square.high == 0 - 2
  assert w.mul_fold(half, 2) == 1
  assert w.rotate_left(1, 1) == 2
  assert w.rotate_left(half, 1) == 1
  assert w.rotate_left(3, 63) == w.words(2147483648, 1)
  assert w.leading_zeros(0) == 64
  assert w.leading_zeros(1) == 63
  assert w.leading_zeros(0 - 1) == 0
  assert w.leading_zeros(half) == 0
  assert w.swap_bytes(w.words(16909060, 84281096)) == w.words(134678021, 67305985)
  assert w.hex(0) == "0x0"
  assert w.hex(255) == "0xff"
  assert w.hex(0 - 1) == "0xffffffffffffffff"
  assert w.hex(-7046029288634856825) == "0x9e3779b185ebca87"
  assert w.word(16909060)[0..4].hex() == "04030201"
  assert w.word(w.words(16909060, 84281096)).hex() == "0807060504030201"
}

test xxh3_matches_reference_vectors {
  let vectors: List[Vector] = [
    Vector(text: "", hash: "0x2d06800538d394c2"),
    Vector(text: "a", hash: "0xe6c632b61e964e1f"),
    Vector(text: "abcdefgh", hash: "0x6f45a76842a96483"),
    Vector(text: "abcdefghijklmnop", hash: "0x3d3ccac9af14d8a8"),
    Vector(text: "abcdefghijklmnopq", hash: "0xca7f3571df47cacf"),
    Vector(text: "x".repeat(100)?, hash: "0xc90984ffdf50ce42"),
    Vector(text: "y".repeat(128)?, hash: "0x22b1c31676fb61ba"),
    Vector(text: "z".repeat(129)?, hash: "0x4e151cfc44a9680c"),
    Vector(text: "q".repeat(240)?, hash: "0x778be05a7922288a"),
    Vector(text: "r".repeat(241)?, hash: "0x4689bd04ca2fe7e"),
    Vector(text: "abcde".repeat(100)?, hash: "0xf654560ddab2790a"),
    Vector(text: "Hello world\n".repeat(30)?, hash: "0x9d50df92107999a9"),
  ]
  for vector in vectors {
    let actual = w.hex(xxh3.of(bytes.from_text(vector.text)))
    assert actual == vector.hash, f"{vector.text.byte_len()} bytes: {actual} != {vector.hash}"
  }
}
