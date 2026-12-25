use src.dynamic.relr as packed

const BASE = 4294967296

pure u32(data: Bytes, at: Int) -> Int { bytes.unpack_le(data, width: 4, offset: at) ?? -1 }

pure bit_of(lo: Int, hi: Int, k: Int) -> Bool {
  let half = if k < 32 { lo } else { hi }
  half.word_and(1.word_shl(k % 32)) != 0
}

# Reads RELR as a loader does: an even word is an address, an odd word a bitmap after it.
pure decode_relr(data: Bytes) -> List[Int] {
  var out: List[Int] = []
  var next = 0
  for i in range(data.len() / 8) {
    let lo = u32(data, i * 8)
    let hi = u32(data, i * 8 + 4)
    if lo.word_and(1) == 0 {
      out += [hi.word_shl(32).word_or(lo)]
      next = hi.word_shl(32).word_or(lo) + 8
    } else {
      for k in range(1, 64) {
        if bit_of(lo, hi, k) { out += [next + (k - 1) * 8] }
      }
      next += 504
    }
  }
  out
}

pure strides(first: Int, step: Int, n: Int) -> List[Int] { [first + step * i for i in range(n)] }

pure words_of(data: Bytes) -> Int { data.len() / 8 }

pure packs(addresses: List[Int]) -> Bytes {
  match packed.relr(addresses) {
    Ok(r) => r.data
    Err(_) => b""
  }
}

pure round_trips(addresses: List[Int]) -> Bool {
  match packed.relr(addresses) {
    Ok(r) => r.unpacked == [] and decode_relr(r.data) == addresses
    Err(_) => false
  }
}

test relr_empty_and_one {
  let none = packed.relr([])?
  assert none.data.len() == 0
  assert none.unpacked == []
  let one = packed.relr([4096])?
  assert one.data == b"\x00\x10\x00\x00\x00\x00\x00\x00"
  assert decode_relr(one.data) == [4096]
}

test relr_start_address_zero {
  assert packs([0]) == b"\x00\x00\x00\x00\x00\x00\x00\x00"
  assert round_trips([0, 8])
}

test relr_adjacent_words_share_one_bitmap {
  let r = packed.relr([4096, 4104, 4120])?
  assert words_of(r.data) == 2
  assert r.data == b"\x00\x10\x00\x00\x00\x00\x00\x00\x0b\x00\x00\x00\x00\x00\x00\x00"
  assert decode_relr(r.data) == [4096, 4104, 4120]
}

test relr_run_exactly_fills_one_bitmap {
  let a = strides(0, 8, 64)
  let r = packed.relr(a)?
  assert words_of(r.data) == 2
  assert r.data[8..] == b"\xff\xff\xff\xff\xff\xff\xff\xff"
  assert decode_relr(r.data) == a
}

test relr_run_one_past_a_bitmap_opens_a_second {
  let a = strides(0, 8, 65)
  let r = packed.relr(a)?
  assert words_of(r.data) == 3
  assert r.data[16..] == b"\x03\x00\x00\x00\x00\x00\x00\x00"
  assert decode_relr(r.data) == a
}

test relr_long_runs {
  for n in [2, 63, 64, 65, 126, 127, 128, 129, 1000] {
    let a = strides(8192, 8, n)
    assert round_trips(a), f"run of {n}"
  }
  # A run of n words is one start address and ceil((n - 1) / 63) bitmaps.
  for n in [2, 63, 64, 65, 127, 128, 1000] {
    let r = packed.relr(strides(8192, 8, n))?
    assert words_of(r.data) == 1 + (n - 1 + 62) / 63, f"run of {n}"
  }
}

test relr_gaps_at_the_exact_limits {
  # The last address the first bitmap after `first` reaches is first + 8 * 63; one word further starts a new group.
  let first = 4096
  let reach = first + 504
  let inside = packed.relr([first, reach])?
  assert words_of(inside.data) == 2
  assert inside.data[8..] == b"\x01\x00\x00\x00\x00\x00\x00\x80"
  assert decode_relr(inside.data) == [first, reach]
  let beyond = packed.relr([first, reach + 8])?
  assert beyond.data == b"\x00\x10\x00\x00\x00\x00\x00\x00\x00\x12\x00\x00\x00\x00\x00\x00"
  assert decode_relr(beyond.data) == [first, reach + 8]
  # Reaching into the second bitmap: the first is full, so a second one follows it.
  let second = packed.relr([first, first + 8, reach + 8])?
  assert words_of(second.data) == 3
  assert decode_relr(second.data) == [first, first + 8, reach + 8]
}

test relr_gap_larger_than_a_bitmap_restarts_with_an_address {
  let first = 4096
  let far = first + 8 + 504 + 504
  let r = packed.relr([first, far])?
  assert words_of(r.data) == 2
  assert decode_relr(r.data) == [first, far]
  let after_bitmap = packed.relr([first, first + 8, first + 8 + 504 + 504 + 8])?
  assert decode_relr(after_bitmap.data) == [first, first + 8, first + 8 + 504 + 504 + 8]
  assert words_of(after_bitmap.data) == 3
}

test relr_never_emits_an_empty_bitmap {
  # Whole bitmaps of gap end the group instead of padding with zero bitmaps.
  let a = [8192, 8192 + 8, 8192 + 8 + 504 + 8]
  let r = packed.relr(a)?
  assert words_of(r.data) == 3
  assert decode_relr(r.data) == a
  for i in range(words_of(r.data)) {
    assert u32(r.data, i * 8) != 1
  }
}

test relr_addresses_above_4_gib {
  let a = [BASE, BASE + 8, BASE + 16, BASE * 3 + 4096, BASE * 3 + 4104]
  assert round_trips(a)
  assert packs([BASE]) == b"\x00\x00\x00\x00\x01\x00\x00\x00"
  assert packs([140737488355328]) == b"\x00\x00\x00\x00\x00\x80\x00\x00"
  let high = [BASE * 1024, BASE * 1024 + 504]
  assert round_trips(high)
}

test relr_bitmap_with_its_top_bit_set {
  let r = packed.relr([BASE, BASE + 8 + 62 * 8])?
  assert r.data == b"\x00\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x80"
  assert decode_relr(r.data) == [BASE, BASE + 496 + 8]
}

test relr_unaligned_addresses_come_back_unpacked {
  let r = packed.relr([4096, 4097, 4104, 4108, 4112])?
  assert r.unpacked == [4097, 4108]
  assert decode_relr(r.data) == [4096, 4104, 4112]
  let only = packed.relr([1, 3])?
  assert only.data.len() == 0
  assert only.unpacked == [1, 3]
  let half = packed.relr([BASE + 4, BASE + 8])?
  assert half.unpacked == [BASE + 4]
}

test relr_unsorted_input_keeps_its_order {
  let a = [4112, 4096, 4104, 4096]
  let r = packed.relr(a)?
  assert decode_relr(r.data) == a
}

test relr_rejects_addresses_it_cannot_hold {
  assert packed.relr([-8]) is Err(_)
  assert packed.relr([4611686018427387904]) is Err(_)
  assert packed.relr([4096, 9223372036854775807]) is Err(_)
  assert packed.relr([4611686018427387896]) is Ok(_)
}

test relr_is_deterministic {
  let a = [4096, 4104, 5000, 9000, 9008]
  assert packs(a) == packs(a)
}

# ---- Android APS2 ----

pure sleb_at(data: Bytes, at: Int) -> List[Int] {
  # [value, next offset]
  var value = 0
  var shift = 0
  var i = at
  var byte = 128
  while byte.word_and(128) != 0 and i < data.len() {
    byte = data.byte_at(i) ?? 0
    i += 1
    value = value.word_or(byte.word_and(127).word_shl(shift))
    shift += 7
  }
  if shift < 64 and byte.word_and(64) != 0 { value = value.word_or((-1).word_shl(shift)) }
  [value, i]
}

# Reads a stream as bionic does, for RELA, and returns the relocations in stream order.
pure decode_android(data: Bytes) -> List[packed.Rela] {
  var out: List[packed.Rela] = []
  if data.len() < 6 or data[..4] != b"APS2" { return out }
  var pos = 4
  let count_at = sleb_at(data, pos)
  pos = count_at[1]
  let total = count_at[0]
  let start = sleb_at(data, pos)
  pos = start[1]
  var offset = start[0]
  var addend = 0
  while out.len() < total and pos < data.len() {
    let size_at = sleb_at(data, pos)
    let flags_at = sleb_at(data, size_at[1])
    pos = flags_at[1]
    let flags = flags_at[0]
    var delta = 0
    var info = 0
    if flags.word_and(2) != 0 {
      let d = sleb_at(data, pos)
      delta = d[0]
      pos = d[1]
    }
    if flags.word_and(1) != 0 {
      let n = sleb_at(data, pos)
      info = n[0]
      pos = n[1]
    }
    if flags.word_and(8) != 0 and flags.word_and(4) != 0 {
      let a = sleb_at(data, pos)
      addend += a[0]
      pos = a[1]
    }
    for _ in range(size_at[0]) {
      if flags.word_and(2) == 0 {
        let d = sleb_at(data, pos)
        delta = d[0]
        pos = d[1]
      }
      offset += delta
      if flags.word_and(1) == 0 {
        let n = sleb_at(data, pos)
        info = n[0]
        pos = n[1]
      }
      if flags.word_and(8) != 0 and flags.word_and(4) == 0 {
        let a = sleb_at(data, pos)
        addend += a[0]
        pos = a[1]
      }
      out += [packed.Rela(offset: offset, sym: info.word_shr(32), kind: info.word_and(4294967295), addend: addend)]
    }
  }
  out
}

pure rela(offset: Int, kind: Int, addend: Int) -> packed.Rela {
  packed.Rela(offset: offset, sym: 0, kind: kind, addend: addend)
}

pure ordered(relocs: List[packed.Rela]) -> List[packed.Rela] {
  relocs |> sort-by .offset |> sort-by .sym |> sort-by .kind
}

pure android_round_trips(relocs: List[packed.Rela]) -> Bool {
  match packed.android(relocs) {
    Ok(data) => decode_android(data) == ordered(relocs)
    Err(_) => false
  }
}

test android_empty_is_the_header {
  assert packed.android([])? == b"APS2\x00\x00"
}

test android_one_relocation_exact_bytes {
  let data = packed.android([rela(16, 8, 5)])?
  assert data == b"APS2\x01\x00\x01\x08\x10\x08\x05"
  assert decode_android(data) == [rela(16, 8, 5)]
}

test android_run_whose_stride_is_its_start_is_one_group {
  # The first delta is from offset 0, so a run joins it only if its stride equals its start.
  let relocs = [rela(8, 8, 0), rela(16, 8, 0), rela(24, 8, 0)]
  let data = packed.android(relocs)?
  assert data == b"APS2\x03\x00\x03\x0b\x08\x08\x00\x00\x00"
  assert decode_android(data) == relocs
}

test android_first_relocation_is_its_own_group_and_the_rest_share_one {
  let relocs = [rela(4096, 8, 100), rela(4104, 8, 200), rela(4112, 8, 300)]
  let data = packed.android(relocs)?
  # Group one: size 1, flags 8, delta 4096, info 8, addend 100. Group two: size 2, flags 11, delta 8, info 8.
  assert data == b"APS2\x03\x00\x01\x08\x80\x20\x08\xe4\x00\x02\x0b\x08\x08\xe4\x00\xe4\x00"
  assert decode_android(data) == relocs
}

test android_stride_change_splits_groups {
  let relocs = [rela(4096, 8, 0), rela(4104, 8, 0), rela(4112, 8, 0), rela(4136, 8, 0), rela(4144, 8, 0)]
  let data = packed.android(relocs)?
  assert data == b"APS2\x05\x00\x01\x08\x80\x20\x08\x00\x02\x0b\x08\x08\x00\x00\x01\x08\x18\x08\x00\x01\x08\x08\x08\x00"
  assert decode_android(data) == relocs
}

test android_a_new_type_or_symbol_splits_groups {
  let relocs = [
    packed.Rela(offset: 8, sym: 0, kind: 8, addend: 0),
    packed.Rela(offset: 16, sym: 0, kind: 8, addend: 0),
    packed.Rela(offset: 24, sym: 1, kind: 8, addend: 0),
    packed.Rela(offset: 32, sym: 1, kind: 8, addend: 0),
  ]
  let data = packed.android(relocs)?
  assert decode_android(data) == relocs
  assert data == b"APS2\x04\x00\x02\x0b\x08\x08\x00\x00\x02\x0b\x08\x88\x80\x80\x80\x10\x00\x00"
}

test android_negative_deltas_in_offsets_and_addends {
  let relocs = [rela(8192, 1, 1000), rela(4096, 2, -5000), rela(100, 3, 7)]
  let data = packed.android(relocs)?
  assert decode_android(data) == relocs
  # kind 1 at 8192, then kind 2 back at 4096: delta -4096 is 0x80 0x40
  assert data[..4] == b"APS2"
  assert android_round_trips(relocs)
}

test android_sleb_boundaries {
  # Deltas around the 1, 2 and 3 byte limits of signed LEB128, both signs.
  var offsets: List[Int] = [0]
  for edge in [63, 64, 8191, 8192, 1048575, 1048576] {
    offsets += [offsets[offsets.len() - 1] + edge]
  }
  var relocs: List[packed.Rela] = []
  for i, offset in offsets {
    relocs += [rela(offset, 1 + i, if i % 2 == 0 { 64 * (i + 1) } else { -64 * (i + 1) })]
  }
  assert android_round_trips(relocs)
  let single = packed.android([rela(63, 1, -64)])?
  assert single == b"APS2\x01\x00\x01\x08\x3f\x01\x40"
  let wide = packed.android([rela(64, 1, 64)])?
  assert wide == b"APS2\x01\x00\x01\x08\xc0\x00\x01\xc0\x00"
}

test android_symbols_and_large_values {
  let relocs = [
    packed.Rela(offset: BASE + 8, sym: 5, kind: 6, addend: BASE),
    packed.Rela(offset: BASE, sym: 5, kind: 6, addend: -BASE),
    packed.Rela(offset: BASE * 1024, sym: 2147483647, kind: 4294967295, addend: 4611686018427387903),
    packed.Rela(offset: 24, sym: 0, kind: 8, addend: -4611686018427387903),
  ]
  assert android_round_trips(relocs)
}

test android_input_order_does_not_change_the_bytes {
  let relocs = [rela(4120, 8, 3), rela(4096, 8, 1), rela(4104, 8, 2), rela(16, 1, 0)]
  let reversed = [relocs[3], relocs[2], relocs[1], relocs[0]]
  assert packed.android(relocs)? == packed.android(reversed)?
  assert android_round_trips(relocs)
}

test android_long_run_is_compact {
  let relocs = [rela(8192 + 8 * i, 8, 0) for i in range(500)]
  let data = packed.android(relocs)?
  assert decode_android(data) == relocs
  # Header 6, the first relocation's group 8, then size (2 bytes), flags, delta, info and 499 addend deltas.
  assert data.len() == 6 + 8 + 5 + 499
}

test android_duplicates_and_zero_stride {
  let relocs = [rela(4096, 8, 1), rela(4096, 8, 1), rela(4096, 8, 2)]
  assert android_round_trips(relocs)
}

test android_rejects_values_it_cannot_hold {
  assert packed.android([rela(-1, 8, 0)]) is Err(_)
  assert packed.android([rela(4611686018427387904, 8, 0)]) is Err(_)
  assert packed.android([packed.Rela(offset: 0, sym: 2147483648, kind: 8, addend: 0)]) is Err(_)
  assert packed.android([packed.Rela(offset: 0, sym: -1, kind: 8, addend: 0)]) is Err(_)
  assert packed.android([rela(0, 4294967296, 0)]) is Err(_)
  assert packed.android([rela(0, -1, 0)]) is Err(_)
  assert packed.android([rela(0, 8, 4611686018427387904)]) is Err(_)
  assert packed.android([rela(0, 8, -4611686018427387904)]) is Err(_)
  assert packed.android([rela(0, 8, 0), rela(-8, 8, 0)]) is Err(_)
}
