use src.contracts.failure
use src.codec.inflate

# Streams made by zlib: a stored block, a fixed-code block (Z_FIXED) and a dynamic-code block.
const STORED = b"\x78\x01\x01\x0c\x00\xf3\xff\x68\x65\x6c\x6c\x6f\x20\x73\x74\x6f\x72\x65\x64\x1e\xd5\x04\xc6"
const FIXED = b"\x78\x01\x4b\x4c\x84\x81\x24\x38\x80\x0b\x25\x02\x00\xb0\xea\x0b\x69"
const DYNAMIC = b"\x78\xda\x5d\x8c\xdd\x11\x40\x30\x10\x06\x5b\xf9\x2a\xd0\x80\x6a\x42\x8e\x84\x93\x23\xbf\xa2\x7a\x19\x4f\x78\xdc\xd9\x9d\x8d\x86\x70\x24\x3b\xae\x18\xbc\x14\x87\x49\x4e\x2c\x69\xdb\x03\x24\x93\x47\x6c\x9a\xd5\x55\xa1\x65\xee\x3f\x84\xc0\x44\x2d\x2b\xc6\x32\x3d\xe6\xbf\xf1\xc9\xbd\x2e\x2d\x63\x28\xa7\x1f\xc8\x8a\x99\x6a\x77\x03\x43\xcd\x2d\x85"
const TEXT = "the quick brown fox jumps over the lazy dog; the lazy dog sleeps while the quick brown fox runs over the hill and the valley."

pure said(result: Result[Bytes, failure.LinkError]) -> Str {
  match result {
    Ok(_) => ""
    Err(failure.LinkError.Malformed {message, ..}) => message
    Err(_) => "other failure"
  }
}

test inflates_a_stored_block {
  assert inflate.zlib("t", STORED, 12)? == b"hello stored"
}

test inflates_a_fixed_block_with_matches {
  assert inflate.zlib("t", FIXED, 30)? == b"aaaaaaaaaabbbbbbbbbbaaaaaaaaaa"
}

test inflates_a_dynamic_block {
  assert inflate.zlib("t", DYNAMIC, 125)? == bytes.from_text(TEXT)
}

test refuses_streams_that_lie {
  assert "truncated or too long" in said(inflate.zlib("t", STORED, 11))
  assert "shorter than it says" in said(inflate.zlib("t", STORED, 13))
  # A fixed block whose first code copies three bytes from one byte back.
  assert "copies from outside" in said(inflate.zlib("t", b"\x78\x01\x03\x02\x00\x00\x00\x00\x00", 3))
  assert "longer than it says" in said(inflate.zlib("t", FIXED, 3))
  assert "not a zlib stream" in said(inflate.zlib("t", b"\x00\x00\x00\x00\x00\x00\x00", 1))
  assert "fails its checksum" in said(inflate.zlib("t", bytes.concat([STORED[..19], b"\x00\x00\x00\x00"]), 12))
  assert "truncated" in said(inflate.zlib("t", STORED[..5], 12))
}

test refuses_every_truncation_without_failing_at_run_time {
  for length in range(DYNAMIC.len()) {
    assert said(inflate.zlib("t", DYNAMIC[..length], 125)) != ""
  }
}

test refuses_every_flipped_byte_of_a_dynamic_stream {
  for at in range(2, DYNAMIC.len() - 4) {
    let flipped = bytes.concat([DYNAMIC[..at], bytes.from_ints([(DYNAMIC.byte_at(at) ?? 0) + 1 - 2 * ((DYNAMIC.byte_at(at) ?? 0) % 2)])?, DYNAMIC[at + 1..]])
    assert said(inflate.zlib("t", flipped, 125)) != ""
  }
}
