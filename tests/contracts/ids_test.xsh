use src.contracts.ids

test accepts_an_in_bounds_range {
  let r = ids.byte_range(8, 16, 24)?
  assert r.offset == 8 and r.size == 16
}

test rejects_overflow_of_offset_plus_size {
  assert ids.byte_range(9223372036854775807, 1, 9223372036854775807) is Err(_)
}

test rejects_a_range_past_the_buffer {
  assert ids.byte_range(8, 17, 24) is Err(_)
}

test rejects_negative_inputs {
  assert ids.byte_range(-1, 0, 8) is Err(_)
  assert ids.dense_index(-1, 4) is Err(_)
}

test rejects_an_index_at_the_count {
  assert ids.dense_index(4, 4) is Err(_)
  assert ids.dense_index(3, 4) is Ok(_)
}
