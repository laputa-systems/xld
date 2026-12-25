use src.contracts.failure
use src.debug.reader

pure message(result: Result[reader.Step, failure.LinkError]) -> Str {
  match result {
    Ok(step) => f"ok {step.value} {step.next}"
    Err(problem) => problem.message
  }
}

test leb128_reads_values_and_next_positions {
  assert message(reader.uleb(b"\xe5\x8e\x26", 0)) == "ok 624485 3"
  assert message(reader.uleb(b"\x80\x01", 1)) == "ok 1 2"
  assert message(reader.uleb(b"\x7f", 0)) == "ok 127 1"
  assert message(reader.uleb(b"\x80", 0)) == "--gdb-index: truncated debug info"
  assert message(reader.sleb(b"\x7f", 0)) == "ok -1 1"
  assert message(reader.sleb(b"\x3f", 0)) == "ok 63 1"
  assert message(reader.sleb(b"\x40", 0)) == "ok -64 1"
  assert message(reader.sleb(b"\xbf\x7f", 0)) == "ok -65 2"
  assert message(reader.sleb(b"\x80\x7f", 0)) == "ok -128 2"
  assert message(reader.sleb(b"\xc0\x00", 0)) == "ok 64 2"
}

test unsigned_fields_of_every_width {
  assert message(reader.uint(b"\x2a", 0, 1)) == "ok 42 1"
  assert message(reader.uint(b"\x34\x12", 0, 2)) == "ok 4660 2"
  assert message(reader.uint(b"\x56\x34\x12", 0, 3)) == "ok 1193046 3"
  assert message(reader.uint(b"\x78\x56\x34\x12", 0, 4)) == "ok 305419896 4"
  assert message(reader.uint(b"\xff\xff\xff\xff\xff\xff\xff\xff", 0, 8)) == "ok -1 8"
  assert message(reader.uint(b"\x01\x02", 1, 2)) == "--gdb-index: truncated debug info"
  assert message(reader.uint(b"\x01", 0, 4)) == "--gdb-index: truncated debug info"
  assert message(reader.uint(b"\x01", -1, 1)) == "--gdb-index: truncated debug info"
}

test strings_end_at_nul_and_report_damage {
  let found = reader.cstr(b"abc\0rest", 0)?
  assert found.data == b"abc"
  assert found.next == 4
  let empty = reader.cstr(b"abc\0rest", 3)?
  assert empty.data == b""
  assert empty.next == 4
  match reader.cstr(b"abc", 0) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--gdb-index: unterminated string in debug info"
  }
  match reader.cstr(b"abc", 9) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--gdb-index: truncated debug info"
  }
  match reader.take(b"ab", 1, 2) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--gdb-index: truncated debug info"
  }
}

test relocations_are_found_by_covering_field {
  let rels = [
    reader.Reloc(offset: 0, shndx: 1, value: 10),
    reader.Reloc(offset: 8, shndx: 2, value: 20),
    reader.Reloc(offset: 16, shndx: 3, value: 30),
  ]
  assert reader.relocated(rels, 0, 8, 7) == 10
  assert reader.relocated(rels, 1, 7, 7) == 7
  assert reader.relocated(rels, 8, 12, 7) == 20
  assert reader.relocated(rels, 9, 12, 7) == 7
  assert reader.relocated(rels, 12, 24, 7) == 30
  assert reader.relocated(rels, 0, 0, 7) == 7
  assert reader.relocated(rels, 17, 24, 7) == 7
}
