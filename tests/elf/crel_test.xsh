use src.elf.crel

const TABLE = b"\x14\x87\x10\x02\x0a\x7c\x20"

test decodes_accumulated_symbols_types_and_addends {
  let entries = crel.decode("a.o", ".crel.text", TABLE, 4, 512)?
  assert entries.len() == 2
  assert entries[0].offset == 256
  assert entries[0].symbol == 2
  assert entries[0].kind == 10
  assert entries[0].addend == -4
  assert entries[1].offset == 260
  assert entries[1].symbol == 2
  assert entries[1].kind == 10
  assert entries[1].addend == -4
}

test rejects_a_symbol_outside_the_table {
  match crel.decode("a.o", ".crel.text", TABLE, 2, 512) {
    Ok(_) => fail "expected a malformed symbol",
    Err(_) => ()
  }
}

test rejects_an_offset_outside_the_section {
  match crel.decode("a.o", ".crel.text", TABLE, 4, 256) {
    Ok(_) => fail "expected a malformed offset",
    Err(_) => ()
  }
}

test rejects_a_truncated_table {
  match crel.decode("a.o", ".crel.text", b"\x14\x87", 4, 512) {
    Ok(_) => fail "expected a malformed table",
    Err(_) => ()
  }
}
