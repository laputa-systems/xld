use src.dynamic.hash as tables

const WORDS = ["", "printf", "malloc", "free", "memcpy", "_start", "environ", "a", "ab", "abc", "main", "__libc_start_main", "puts", "getenv", "setenv", "strlen", "strcmp", "open", "close", "read", "write", "exit", "_exit", "qsort", "bsearch"]

pure u32(data: Bytes, at: Int) -> Int { bytes.unpack_le(data, width: 4, offset: at) ?? -1 }

pure bloom_has(data: Bytes, at: Int, bits: Int, h: Int) -> Bool {
  let w = (h / 64) % bits
  let lo = u32(data, at + w * 8)
  let hi = u32(data, at + w * 8 + 4)
  var ok = true
  for bit in [h % 64, h.word_shr(26) % 64] {
    let half = if bit < 32 { lo } else { hi }
    if half.word_and(1.word_shl(bit % 32)) == 0 { ok = false }
  }
  ok
}

# Looks a name up as a loader does; names[i] is dynsym index i + base.
pure gnu_find(table: Bytes, names: List[Str], base: Int, name: Str) -> Int {
  let nb = u32(table, 0)
  let first = u32(table, 4)
  let bloom = u32(table, 8)
  let h = tables.gnu_of(name)
  if !bloom_has(table, 16, bloom, h) { return -1 }
  let buckets = 16 + bloom * 8
  let chain = buckets + nb * 4
  var i = u32(table, buckets + (h % nb) * 4)
  if i < first or i == 0 { return -1 }
  var found = -1
  var going = true
  while going {
    let entry = u32(table, chain + (i - first) * 4)
    if entry.word_or(1) == h.word_or(1) and names[i - base] == name {
      found = i
      going = false
    } else if entry.word_and(1) == 1 {
      going = false
    } else {
      i += 1
    }
  }
  found
}

pure sysv_find(table: Bytes, names: List[Str], name: Str) -> Int {
  let nb = u32(table, 0)
  var i = u32(table, 8 + (tables.sysv_of(name) % nb) * 4)
  var found = -1
  while i != 0 and found < 0 {
    if names[i] == name {
      found = i
    } else {
      i = u32(table, 8 + nb * 4 + i * 4)
    }
  }
  found
}

test known_hashes {
  assert tables.gnu_of("printf") == 359345080
  assert tables.sysv_of("printf") == 125371814
  assert tables.gnu_of("") == 5381
  assert tables.sysv_of("") == 0
}

test sysv_finds_every_name_and_no_absent_one {
  let names = WORDS
  let table = tables.sysv(names)?
  assert table.len() == (2 + 2 * names.len()) * 4
  for i, name in names {
    if i > 0 { assert sysv_find(table, names, name) == i, name }
  }
  assert sysv_find(table, names, "absent") == -1
  assert sysv_find(table, names, "printfx") == -1
}

test sysv_with_only_the_null_symbol {
  let table = tables.sysv([""])?
  assert table.len() == 16
}

test gnu_order_is_by_bucket_and_stable {
  let names = WORDS[1..]
  let order = tables.gnu_order(names)
  assert order.len() == names.len()
  assert (order |> sort()) == [i for i in range(names.len())]
  var last = -1
  for i in order {
    let b = tables.gnu_of(names[i]) % (names.len() / 8 + 1)
    assert b >= last
    last = b
  }
  assert tables.gnu_order(["x", "x"]) == [0, 1]
}

test gnu_finds_every_name_and_no_absent_one {
  let names = WORDS[1..]
  let ordered = [names[i] for i in tables.gnu_order(names)]
  let table = tables.gnu(ordered, 3)?
  for i, name in ordered {
    assert gnu_find(table, ordered, 3, name) == 3 + i, name
  }
  assert gnu_find(table, ordered, 3, "absent") == -1
  assert gnu_find(table, ordered, 3, "printfx") == -1
}

test gnu_header_and_empty {
  let table = tables.gnu([], 1)?
  assert table.len() == 16 + 8 + 4
  assert u32(table, 0) == 1
  assert u32(table, 12) == 26
  let big = tables.gnu(["a", "b", "c", "d", "e", "f", "g", "h", "i"], 1)?
  assert u32(big, 0) == 2
  assert u32(big, 8) == 1
}

test gnu_rejects_an_index_beyond_32_bits {
  assert tables.gnu(["a"], 4294967296) is Err(_)
  assert tables.gnu(["a"], -1) is Err(_)
}
