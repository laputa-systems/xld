use src.contracts.failure
use src.elf.fields

pure sample() -> Bytes {
  b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c"
}

test reads_unsigned_fields_little_endian {
  assert fields.u16("t", sample(), 0)? == 513
  assert fields.u16("t", sample(), 1)? == 770
  assert fields.u32("t", sample(), 0)? == 67305985
  assert fields.u32("t", sample(), 4)? == 134678021
  assert fields.u64("t", sample(), 0)? == 578437695752307201
  assert fields.u64("t", sample(), 4)? == 867798387104613893
}

test reads_a_negative_signed_word {
  assert fields.u64("t", b"\xff\xff\xff\xff\xff\xff\xff\xff", 0)? == -1
}

pure rejected(result: Result[Int, failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

test refuses_fields_outside_the_buffer {
  assert rejected(fields.u16("t", sample(), -1))
  assert rejected(fields.u16("t", sample(), 11))
  assert rejected(fields.u16("t", b"\x01", 0))
  assert rejected(fields.u32("t", sample(), -1))
  assert rejected(fields.u32("t", sample(), 9))
  assert rejected(fields.u32("t", b"\x01\x02", 0))
  assert rejected(fields.u64("t", sample(), -1))
  assert rejected(fields.u64("t", sample(), 5))
  assert rejected(fields.u64("t", b"\x01\x02\x03\x04", 0))
}
