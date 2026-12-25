##! x86-64 relocations (System V ABI, AMD64 supplement, table 4.9).

use src.contracts.relocation

const R_X86_64_NONE = 0
const R_X86_64_64 = 1
const R_X86_64_PC32 = 2
const R_X86_64_PLT32 = 4
const R_X86_64_32 = 10
const R_X86_64_32S = 11
const R_X86_64_16 = 12
const R_X86_64_PC16 = 13
const R_X86_64_8 = 14
const R_X86_64_PC8 = 15
const R_X86_64_PC64 = 24

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_X86_64_NONE { return 0 }
  if kind == R_X86_64_64 or kind == R_X86_64_PC64 { return 8 }
  if kind == R_X86_64_16 or kind == R_X86_64_PC16 { return 2 }
  if kind == R_X86_64_8 or kind == R_X86_64_PC8 { return 1 }
  if kind == R_X86_64_PC32 or kind == R_X86_64_PLT32 or kind == R_X86_64_32 or kind == R_X86_64_32S { return 4 }
  null
}

pure unsigned(value: Int, size: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_le(value, size) {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit: outside the unsigned range 0..{(1).word_shl(size * 8) - 1}"))
  }
}

pure signed(value: Int, size: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_signed(value, size, "little") {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit: outside the signed range {0 - (1).word_shl(size * 8 - 1)}..{(1).word_shl(size * 8 - 1) - 1}"))
  }
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  if kind == R_X86_64_NONE { return Ok(before) }
  if kind == R_X86_64_64 { return signed(absolute, 8) }
  if kind == R_X86_64_32 { return unsigned(absolute, 4) }
  if kind == R_X86_64_32S { return signed(absolute, 4) }
  if kind == R_X86_64_16 { return unsigned(absolute, 2) }
  if kind == R_X86_64_8 { return unsigned(absolute, 1) }
  if kind == R_X86_64_PC8 { return signed(absolute - operands.place, 1) }
  if kind == R_X86_64_PC16 { return signed(absolute - operands.place, 2) }
  if kind == R_X86_64_PC64 { return signed(absolute - operands.place, 8) }
  signed(absolute - operands.place, 4)
}
