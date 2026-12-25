use src.codec.zstd_writer

test writes_an_empty_frame {
  assert zstd_writer.compress(3, b"")? == b"\x28\xb5\x2f\xfd\x20\x00\x01\x00\x00"
}

test writes_a_raw_block {
  assert zstd_writer.compress(3, b"abc")? == b"\x28\xb5\x2f\xfd\x20\x03\x19\x00\x00abc"
}

test writes_an_rle_block {
  assert zstd_writer.compress(3, b"aaaa")? == b"\x28\xb5\x2f\xfd\x20\x04\x23\x00\x00a"
}

test chooses_a_two_byte_content_size {
  let data = bytes.from_ints([1 for _ in range(256)])?
  let frame = zstd_writer.compress(3, data)?
  assert frame[..7] == b"\x28\xb5\x2f\xfd\x60\x00\x00"
}

test splits_large_inputs_into_blocks {
  let data = bytes.from_ints([9 for _ in range(70000)])?
  let frame = zstd_writer.compress(3, data)?
  assert frame == b"\x28\xb5\x2f\xfd\xa0\x70\x11\x01\x00\x02\x00\x08\x09\x83\x8b\x00\x09"
}
