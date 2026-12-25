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
