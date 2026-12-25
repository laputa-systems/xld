use src.codec.xxh64

test matches_reference_values {
  assert xxh64.compute(b"") == -1205034819632174695
  assert xxh64.compute(b"a") == -3292477735350538661
  assert xxh64.compute(b"abc") == 4952883123889572249
  assert xxh64.compute(b"hello") == 2794345569481354659
}

test hashes_more_than_one_stripe {
  assert xxh64.compute(bytes.from_text("the quick brown fox jumps over the lazy dog")) == -1337214824225331310
  assert xxh64.compute(bytes.from_ints([120 for _ in range(31)])?) == 6979749295578388976
  assert xxh64.compute(bytes.from_ints([121 for _ in range(32)])?) == 7267155159012462182
  assert xxh64.compute(bytes.from_ints([122 for _ in range(33)])?) == -4241244798057577880
  assert xxh64.compute(bytes.from_ints([index % 256 for index in range(100)])?) == 7692681977284421015
}
