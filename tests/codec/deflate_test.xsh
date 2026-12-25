use src.codec.deflate
use src.codec.inflate

const TEXT = "the quick brown fox jumps over the lazy dog; the lazy dog sleeps while the quick brown fox runs over the hill and the valley."

pure round_trip(level: Int, data: Bytes) -> Bool {
  let packed = deflate.zlib(level, data)?
  inflate.zlib("t", packed, data.len())? == data
}

test writes_a_stored_stream_at_level_zero {
  let packed = deflate.zlib(0, b"hello")?
  assert packed == b"\x78\x01\x01\x05\x00\xfa\xffhello\x06\x2c\x02\x15"
}

test round_trips_an_empty_input {
  for level in [0, 1, 6, 9] {
    assert round_trip(level, b"")
  }
}

test round_trips_text_at_every_level {
  for level in range(10) {
    assert round_trip(level, bytes.from_text(TEXT))
  }
}

test round_trips_repeating_and_mixed_bytes {
  let repeating = bytes.from_ints([7 for _ in range(5000)])?
  let mixed = bytes.from_ints([(index * 37 + index / 11) % 256 for index in range(10000)])?
  for level in [1, 3, 6, 9] {
    assert round_trip(level, repeating)
    assert round_trip(level, mixed)
    assert round_trip(level, bytes.concat([mixed, repeating, mixed]))
  }
}

test compresses_repetitive_data_much_smaller {
  let data = bytes.from_ints([42 for _ in range(4096)])?
  let packed = deflate.zlib(6, data)?
  assert packed.len() < 100
}

test refuses_unknown_level_by_clamping_to_zero_through_nine {
  assert deflate.zlib(-3, b"abc")? == deflate.zlib(0, b"abc")?
  assert deflate.zlib(40, b"abc")? == deflate.zlib(9, b"abc")?
}
