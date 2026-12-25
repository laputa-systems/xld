use src.codec.adler32

test starts_at_one {
  assert adler32.compute(b"") == 1
}

test matches_known_checksums {
  assert adler32.compute(b"abc") == 38600999
  assert adler32.compute(b"Wikipedia") == 300286872
  assert adler32.compute(b"hello stored") == 517276870
}

test reduces_large_inputs {
  let data = bytes.from_ints([255 for _ in range(10000)])?
  assert adler32.compute(data) == 3055807275
}
