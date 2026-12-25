use src.contracts.failure
use src.dynamic.hash as sysv
use src.dynamic.versions

# A `.dynstr` image and where each string sits in it, as a caller places the strings a plan names.
type StrTab = {image: Bytes, at: Map[Int]}

type Aux = {hash: Int, flags: Int, other: Int, name: Int, next: Int}
type Need = {version: Int, count: Int, file: Int, aux: Int, next: Int, auxes: List[Aux]}
type Def = {version: Int, flags: Int, ndx: Int, count: Int, hash: Int, aux: Int, next: Int, name: Int, name_next: Int}

pure u16(data: Bytes, at: Int) -> Int { bytes.unpack_le(data, width: 2, offset: at) ?? -1 }

pure u32(data: Bytes, at: Int) -> Int { bytes.unpack_le(data, width: 4, offset: at) ?? -1 }

# Offset 0 holds the null string; each string follows with its NUL. A string appears once.
pure place(strings: List[Str]) -> StrTab {
  var raw: List[Int] = [0]
  var at: Map[Int] = {}
  for name in strings {
    if name not in at {
      at[name] = raw.len()
      for byte in bytes.from_text(name) { raw += [byte] }
      raw += [0]
    }
  }
  StrTab(image: bytes.from_ints(raw)?, at: at)
}

pure off(tab: StrTab, name: Str) -> Int { tab.at.get(name) ?? -1 }

# Reads the `.gnu.version` array back: one 16-bit index per entry.
pure read_versym(data: Bytes) -> List[Int] {
  var out: List[Int] = []
  for i in range(data.len() / 2) { out += [u16(data, i * 2)] }
  out
}

# Walks the `vn_next` chain of `.gnu.version_r` from offset 0 and the `vna_next` chain of each group's auxes.
pure read_verneed(data: Bytes) -> List[Need] {
  var out: List[Need] = []
  var pos = 0
  var going = data.len() > 0
  while going {
    let count = u16(data, pos + 2)
    let aux = u32(data, pos + 8)
    let next = u32(data, pos + 12)
    var auxes: List[Aux] = []
    var ap = pos + aux
    for i in range(count) {
      let entry = Aux(
        hash: u32(data, ap), flags: u16(data, ap + 4), other: u16(data, ap + 6), name: u32(data, ap + 8),
        next: u32(data, ap + 12),
      )
      auxes += [entry]
      if i + 1 < count {
        if entry.next == 0 { return out }
        ap += entry.next
      }
    }
    out += [Need(version: u16(data, pos), count: count, file: u32(data, pos + 4), aux: aux, next: next, auxes: auxes)]
    if next == 0 { going = false } else { pos += next }
  }
  out
}

# Walks the `vd_next` chain of `.gnu.version_d` from offset 0; each record carries one verdaux here.
pure read_verdef(data: Bytes) -> List[Def] {
  var out: List[Def] = []
  var pos = 0
  var going = data.len() > 0
  while going {
    let aux = u32(data, pos + 12)
    let next = u32(data, pos + 16)
    out += [
      Def(
        version: u16(data, pos), flags: u16(data, pos + 2), ndx: u16(data, pos + 4), count: u16(data, pos + 6),
        hash: u32(data, pos + 8), aux: aux, next: next, name: u32(data, pos + aux),
        name_next: u32(data, pos + aux + 4),
      ),
    ]
    if next == 0 { going = false } else { pos += next }
  }
  out
}

test empty_tables {
  let plan = versions.plan(versions.Request(soname: "out.so", definitions: [], guarded: [], symbols: []))?
  assert plan.versym == []
  assert plan.defs == []
  assert plan.needs == []
  assert plan.strings == []
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  assert t.versym == b""
  assert t.verneed == b""
  assert t.verdef == b""
  assert t.verneed_count == 0
  assert t.verdef_count == 0
  assert t.strings == []
}

test unversioned_symbols_alone_emit_no_version_section {
  let request = versions.Request(soname: "out.so", definitions: [], guarded: [], symbols: [.Undef, .Plain, .Undef])
  let plan = versions.plan(request)?
  assert plan.versym == []
  assert plan.strings == []
  assert versions.encode(plan, place(plan.strings).at)?.versym == b""
}

test one_library_one_version_round_trips {
  let request = versions.Request(
    soname: "prog", definitions: [], guarded: [],
    symbols: [.Undef, .Plain, .Needed("libx.so", "GLIBC_2.2.5", 2), .Needed("libx.so", "GLIBC_2.2.5", 2)],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0, 0, 1, 2, 2]
  assert plan.defs == []
  assert plan.needs.len() == 1
  assert plan.needs[0].library == "libx.so"
  assert [a.name for a in plan.needs[0].auxes] == ["GLIBC_2.2.5"]
  assert [a.index for a in plan.needs[0].auxes] == [2]
  assert plan.strings == ["libx.so", "GLIBC_2.2.5"]
  let tab = place(plan.strings)
  assert tab.at.get("") is Err(_)
  assert tab.image.len() == 1 + 8 + 12
  let t = versions.encode(plan, tab.at)?
  assert t.versym == bytes.from_ints([0, 0, 0, 0, 1, 0, 2, 0, 2, 0])?
  assert read_versym(t.versym) == [0, 0, 1, 2, 2]
  assert t.verneed_count == 1
  assert t.verdef_count == 0
  assert t.verdef == b""
  assert t.verneed.len() == 32
  let groups = read_verneed(t.verneed)
  assert groups.len() == 1
  assert groups[0].version == 1
  assert groups[0].count == 1
  assert groups[0].file == off(tab, "libx.so")
  assert groups[0].aux == 16
  assert groups[0].next == 0
  assert groups[0].auxes[0].hash == sysv.sysv_of("GLIBC_2.2.5")
  assert groups[0].auxes[0].flags == 0
  assert groups[0].auxes[0].other == 2
  assert groups[0].auxes[0].name == off(tab, "GLIBC_2.2.5")
  assert groups[0].auxes[0].next == 0
  assert t.strings == plan.strings
}

test two_libraries_share_a_version_name {
  let request = versions.Request(
    soname: "prog", definitions: [], guarded: [],
    symbols: [
      .Needed("libb.so", "VERS_1.0", 2),
      .Needed("liba.so", "VERS_1.1", 3),
      .Needed("liba.so", "VERS_1.0", 2),
      .Needed("libb.so", "VERS_1.0", 2),
    ],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0, 4, 3, 2, 4]
  assert [n.library for n in plan.needs] == ["liba.so", "libb.so"]
  assert [a.name for a in plan.needs[0].auxes] == ["VERS_1.0", "VERS_1.1"]
  assert [a.index for a in plan.needs[0].auxes] == [2, 3]
  assert [a.name for a in plan.needs[1].auxes] == ["VERS_1.0"]
  assert [a.index for a in plan.needs[1].auxes] == [4]
  assert plan.strings == ["liba.so", "VERS_1.0", "VERS_1.1", "libb.so"]
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  assert t.verneed_count == 2
  let groups = read_verneed(t.verneed)
  assert groups.len() == 2
  assert groups[0].count == 2
  assert groups[0].file == off(tab, "liba.so")
  assert groups[0].next == 16 + 2 * 16
  assert groups[0].auxes[0].hash == sysv.sysv_of("VERS_1.0")
  assert groups[0].auxes[0].other == 2
  assert groups[0].auxes[0].name == off(tab, "VERS_1.0")
  assert groups[0].auxes[0].next == 16
  assert groups[0].auxes[1].hash == sysv.sysv_of("VERS_1.1")
  assert groups[0].auxes[1].other == 3
  assert groups[0].auxes[1].name == off(tab, "VERS_1.1")
  assert groups[0].auxes[1].next == 0
  assert groups[1].count == 1
  assert groups[1].file == off(tab, "libb.so")
  assert groups[1].next == 0
  assert groups[1].auxes[0].hash == sysv.sysv_of("VERS_1.0")
  assert groups[1].auxes[0].other == 4
  assert groups[1].auxes[0].name == off(tab, "VERS_1.0")
  assert groups[1].auxes[0].next == 0
  assert t.verneed.len() == 16 + 2 * 16 + 16 + 16

  # Swapping the input order does not change the tables, only which symbol holds which index.
  let reversed = versions.Request(
    soname: "prog", definitions: [], guarded: [],
    symbols: [.Needed("libb.so", "VERS_1.0", 2), .Needed("liba.so", "VERS_1.0", 2), .Needed("liba.so", "VERS_1.1", 3)],
  )
  let other = versions.plan(reversed)?
  assert other.versym == [0, 4, 2, 3]
  assert other.needs.len() == 2
  let other_tab = place(other.strings)
  assert other.strings == plan.strings
  assert versions.encode(other, other_tab.at)?.verneed == t.verneed
}

test hidden_bit {
  let request = versions.Request(
    soname: "libv.so", definitions: ["V1", "V2"], guarded: [],
    symbols: [.Defined("V1", false), .Defined("V1", true), .Defined("V2", false), .Undef, .Needed("libx.so", "X_1", 2)],
  )
  let plan = versions.plan(request)?
  assert plan.defs == ["libv.so", "V1", "V2"]
  assert plan.versym == [0, 2, 2 + 32768, 3, 0, 4]
  assert plan.strings == ["libv.so", "V1", "V2", "libx.so", "X_1"]
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  assert read_versym(t.versym) == [0, 2, 32770, 3, 0, 4]
  assert t.verdef_count == 3
  assert t.verdef.len() == 3 * 28
  assert t.verneed_count == 1
  let defs = read_verdef(t.verdef)
  assert defs.len() == 3
  assert defs[0].version == 1
  assert defs[0].flags == 1
  assert defs[0].ndx == 1
  assert defs[0].count == 1
  assert defs[0].hash == sysv.sysv_of("libv.so")
  assert defs[0].aux == 20
  assert defs[0].next == 28
  assert defs[0].name == off(tab, "libv.so")
  assert defs[0].name_next == 0
  for i, expected in ["V1", "V2"] {
    assert defs[i + 1].version == 1
    assert defs[i + 1].flags == 0
    assert defs[i + 1].ndx == 2 + i
    assert defs[i + 1].count == 1
    assert defs[i + 1].hash == sysv.sysv_of(expected)
    assert defs[i + 1].aux == 20
    assert defs[i + 1].next == (if i == 0 { 28 } else { 0 })
    assert defs[i + 1].name == off(tab, expected)
    assert defs[i + 1].name_next == 0
  }
  let groups = read_verneed(t.verneed)
  assert groups.len() == 1
  assert groups[0].auxes[0].other == 4
  assert groups[0].auxes[0].name == off(tab, "X_1")
}

test one_version_definition_is_a_base_record_and_one_named_record {
  let request = versions.Request(
    soname: "libv.so", definitions: ["V1"], guarded: [], symbols: [.Defined("V1", true)],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0, 32770]
  assert plan.defs == ["libv.so", "V1"]
  assert plan.needs == []
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  assert t.verdef_count == 2
  assert t.verneed == b""
  assert t.verneed_count == 0
  assert t.verdef.len() == 56
  let defs = read_verdef(t.verdef)
  assert defs[0].flags == 1
  assert defs[1].flags == 0
  assert defs[0].next == 28
  assert defs[1].next == 0
  assert defs[1].hash == sysv.sysv_of("V1")
  assert defs[1].name == off(tab, "V1")
}

test definitions_only_still_emit_versym {
  let request = versions.Request(
    soname: "libv.so", definitions: ["V1"], guarded: [], symbols: [],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0]
  assert plan.defs == ["libv.so", "V1"]
  assert plan.needs == []
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  assert read_versym(t.versym) == [0]
  assert t.verdef_count == 2
}

test guarded_library_gets_the_relr_guard_first {
  let request = versions.Request(
    soname: "prog", definitions: [], guarded: ["libc.so.6"],
    symbols: [.Needed("libc.so.6", "GLIBC_2.2.5", 2), .Needed("libc.so.6", "GLIBC_2.3", 3)],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0, 3, 4]
  assert [a.name for a in plan.needs[0].auxes] == ["GLIBC_ABI_DT_RELR", "GLIBC_2.2.5", "GLIBC_2.3"]
  assert [a.index for a in plan.needs[0].auxes] == [2, 3, 4]
  assert plan.strings == ["libc.so.6", "GLIBC_ABI_DT_RELR", "GLIBC_2.2.5", "GLIBC_2.3"]
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  let groups = read_verneed(t.verneed)
  assert groups.len() == 1
  assert groups[0].count == 3
  assert groups[0].auxes[0].hash == sysv.sysv_of("GLIBC_ABI_DT_RELR")
  assert groups[0].auxes[0].other == 2
  assert groups[0].auxes[0].name == off(tab, "GLIBC_ABI_DT_RELR")
  assert groups[0].auxes[1].other == 3
  assert groups[0].auxes[2].other == 4
  assert groups[0].auxes[2].next == 0
}

test guard_follows_the_definitions {
  let request = versions.Request(
    soname: "libv.so", definitions: ["V1"], guarded: ["libc.so.6"],
    symbols: [.Defined("V1", false), .Needed("libc.so.6", "GLIBC_2.2.5", 2)],
  )
  let plan = versions.plan(request)?
  assert plan.versym == [0, 2, 4]
  assert [a.index for a in plan.needs[0].auxes] == [3, 4]
  assert plan.defs == ["libv.so", "V1"]
  assert plan.strings == ["libv.so", "V1", "libc.so.6", "GLIBC_ABI_DT_RELR", "GLIBC_2.2.5"]
}

test an_unguarded_library_gets_no_guard {
  let request = versions.Request(
    soname: "prog", definitions: [], guarded: ["libc.so.6"],
    symbols: [.Needed("libm.so.6", "GLIBC_2.2.5", 2)],
  )
  let plan = versions.plan(request)?
  assert [a.name for a in plan.needs[0].auxes] == ["GLIBC_2.2.5"]
  assert plan.versym == [0, 2]
}

test strings_are_kept_once_and_in_order {
  let request = versions.Request(
    soname: "out.so", definitions: ["V1"], guarded: [],
    symbols: [.Defined("V1", false), .Needed("V1", "V1", 2)],
  )
  let plan = versions.plan(request)?
  assert plan.defs == ["out.so", "V1"]
  assert plan.strings == ["out.so", "V1"]
  assert plan.versym == [0, 2, 3]
  let tab = place(plan.strings)
  let t = versions.encode(plan, tab.at)?
  let groups = read_verneed(t.verneed)
  assert groups[0].file == off(tab, "V1")
  assert groups[0].auxes[0].name == off(tab, "V1")
  assert read_verdef(t.verdef)[0].name == off(tab, "out.so")
  assert read_verdef(t.verdef)[1].name == off(tab, "V1")
}

test encode_uses_the_given_offsets {
  let request = versions.Request(
    soname: "out.so", definitions: ["V1"], guarded: [], symbols: [.Needed("liba.so", "W", 2)],
  )
  let plan = versions.plan(request)?
  var at: Map[Int] = {}
  at["out.so"] = 40
  at["V1"] = 17
  at["liba.so"] = 5
  at["W"] = 90
  let t = versions.encode(plan, at)?
  let defs = read_verdef(t.verdef)
  assert defs[0].name == 40
  assert defs[1].name == 17
  let groups = read_verneed(t.verneed)
  assert groups[0].file == 5
  assert groups[0].auxes[0].name == 90
}

test encode_refuses_a_missing_offset {
  let request = versions.Request(soname: "out.so", definitions: [], guarded: [], symbols: [.Needed("liba.so", "W", 2)])
  let plan = versions.plan(request)?
  var at: Map[Int] = {}
  at["liba.so"] = 5
  match versions.encode(plan, at) {
    Err(failure.LinkError.Malformed {input, ..}) => assert input == "symbol versions"
    else => assert false, "accepted"
  }
  var aux_at: Map[Int] = {}
  aux_at["liba.so"] = 5
  aux_at["W"] = 13
  assert versions.encode(plan, aux_at) is Ok(_)
  let versioned = versions.Request(soname: "out.so", definitions: ["V1"], guarded: [], symbols: [])
  let defs_plan = versions.plan(versioned)?
  var defs_at: Map[Int] = {}
  defs_at["out.so"] = 5
  match versions.encode(defs_plan, defs_at) {
    Err(failure.LinkError.Malformed {input, ..}) => assert input == "symbol versions"
    else => assert false, "accepted"
  }
  var both_at: Map[Int] = {}
  both_at["out.so"] = 5
  both_at["V1"] = 15
  assert versions.encode(defs_plan, both_at) is Ok(_)
}

test plan_refuses_bad_requests {
  let dup = versions.Request(soname: "out.so", definitions: ["V1", "V1"], guarded: [], symbols: [])
  assert versions.plan(dup) is Err(_)
  let unknown = versions.Request(soname: "out.so", definitions: ["V1"], guarded: [], symbols: [.Defined("V2", false)])
  assert versions.plan(unknown) is Err(_)
  let low = versions.Request(soname: "out.so", definitions: [], guarded: [], symbols: [.Needed("libx.so", "W", 1)])
  assert versions.plan(low) is Err(_)
  let high = versions.Request(soname: "out.so", definitions: [], guarded: [], symbols: [.Needed("libx.so", "W", 32768)])
  assert versions.plan(high) is Err(_)
  let two_indices = versions.Request(
    soname: "out.so", definitions: [], guarded: [],
    symbols: [.Needed("libx.so", "W", 2), .Needed("libx.so", "W", 3)],
  )
  assert versions.plan(two_indices) is Err(_)
  let two_names = versions.Request(
    soname: "out.so", definitions: [], guarded: [],
    symbols: [.Needed("libx.so", "A", 2), .Needed("libx.so", "B", 2)],
  )
  assert versions.plan(two_names) is Err(_)
  let same_in_two_libraries = versions.Request(
    soname: "out.so", definitions: [], guarded: [],
    symbols: [.Needed("libx.so", "W", 2), .Needed("liby.so", "W", 3)],
  )
  assert versions.plan(same_in_two_libraries) is Ok(_)
}

test more_than_32767_versions_refused {
  let most_defs = [f"V{i}" for i in range(32766)]
  let fits = versions.Request(soname: "out.so", definitions: most_defs, guarded: [], symbols: [])
  let plan = versions.plan(fits)?
  assert plan.defs.len() == 32767
  assert plan.versym == [0]
  let too_many_defs = [f"V{i}" for i in range(32767)]
  let over = versions.Request(soname: "out.so", definitions: too_many_defs, guarded: [], symbols: [])
  match versions.plan(over) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "symbol versions"
    else => assert false, "accepted"
  }
  let one_more_needed = versions.Request(
    soname: "out.so", definitions: most_defs, guarded: [], symbols: [.Needed("libx.so", "W", 2)],
  )
  match versions.plan(one_more_needed) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "symbol versions"
    else => assert false, "accepted"
  }
  let guarded_over = versions.Request(
    soname: "out.so", definitions: most_defs, guarded: ["libc.so.6"],
    symbols: [.Needed("libc.so.6", "GLIBC_2.2.5", 2)],
  )
  match versions.plan(guarded_over) {
    Err(failure.LinkError.Limit {limit, ..}) => assert limit == "symbol versions"
    else => assert false, "accepted"
  }
}
