use src.contracts.relocation
use src.reloc.amd64

pure failure_message(kind: Int, before: Bytes, symbol: Int) -> Str {
  let operands = relocation.Operands(symbol: symbol, addend: 0, place: 0)
  match amd64.encode(kind, before, operands) {
    Ok(_) => "accepted"
    Err(error) => error.message
  }
}

test unknown_type_has_no_width {
  assert amd64.width(999) == null
  assert amd64.width(3) == null
}

test widths_of_implemented_types {
  assert amd64.width(14) == 1
  assert amd64.width(15) == 1
  assert amd64.width(12) == 2
  assert amd64.width(13) == 2
  assert amd64.width(24) == 8
}

test unsigned_8_error_names_value_and_range {
  let message = failure_message(14, bytes.from_ints([0])?, 256)
  assert message == "256 does not fit: outside the unsigned range 0..255", message
}

test signed_pc8_error_names_value_and_range {
  let message = failure_message(15, bytes.from_ints([0])?, 128)
  assert message == "128 does not fit: outside the signed range -128..127", message
}

test signed_32_error_names_value_and_range {
  let message = failure_message(11, bytes.from_ints([0, 0, 0, 0])?, 2147483648)
  assert message == "2147483648 does not fit: outside the signed range -2147483648..2147483647", message
}

test an_unresolved_weak_plt_call_skips_the_range_check {
  let field = bytes.from_ints([0, 0, 0, 0]) ?? b""
  let far = 4294967320
  match amd64.encode(4, field, relocation.Operands(symbol: 0, addend: 0, place: far, weak_undefined: true)) {
    Ok(result) => assert result.hex() == "e8ffffff", result.hex()
    Err(error) => assert false, error.message
  }
  match amd64.encode(4, field, relocation.Operands(symbol: 0, addend: 0, place: far)) {
    Ok(_) => assert false, "far call"
    Err(_) => ()
  }
  match amd64.encode(2, field, relocation.Operands(symbol: 0, addend: 0, place: far, weak_undefined: true)) {
    Ok(_) => assert false, "far pc32"
    Err(_) => ()
  }
}

test got_load_relaxation_rewrites_the_instruction_before_the_field {
  assert amd64.relax_got_prefix(41, b"\x90\xff\x15")?.hex() == "40e8"
  assert amd64.relax_got_prefix(41, b"\x90\xff\x25")?.hex() == "40e9"
  assert amd64.relax_got_prefix(42, b"\x48\x8b\x05")?.hex() == "488d05"
  assert amd64.relax_got_prefix(42, b"\x4c\x8b\x3d")?.hex() == "4c8d3d"
  assert amd64.relax_got_prefix(42, b"\x48\x8b\x04") == null
  assert amd64.relax_got_prefix_len(41) == 2
  assert amd64.relax_got_prefix_len(42) == 3
  assert amd64.relax_got_prefix(43, b"\x48\x8b\x05")?.hex() == "488d05"
  assert amd64.relax_got_prefix(43, b"\x4c\x8b\x3d")?.hex() == "4c8d3d"
  assert amd64.relax_got_prefix(43, b"\x48\x8b\x04") == null
  assert amd64.relax_got_prefix(43, b"\x40\x8b\x05") == null
  assert amd64.relax_got_prefix_len(43) == 3
}

test size_relocations_use_the_symbol_size_and_width {
  assert amd64.width(32) == 4
  assert amd64.width(33) == 8
  assert amd64.width(43) == 4
  assert amd64.reference(32) is relocation.SymbolSize
  assert amd64.reference(33) is relocation.SymbolSize
  assert amd64.reference(43) is relocation.Slot
  match amd64.encode(32, b"\0\0\0\0", relocation.Operands(symbol: 26, addend: 0, place: 0)) {
    Ok(field) => assert field.hex() == "1a000000", field.hex()
    Err(error) => assert false, error.message
  }
  match amd64.encode(33, b"\0\0\0\0\0\0\0\0", relocation.Operands(symbol: 61, addend: 0, place: 0)) {
    Ok(field) => assert field.hex() == "3d00000000000000", field.hex()
    Err(error) => assert false, error.message
  }
}
