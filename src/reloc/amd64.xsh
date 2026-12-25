##! x86-64 relocations (System V ABI, AMD64 supplement, table 4.9).

use src.contracts.relocation

const R_X86_64_NONE = 0
const R_X86_64_64 = 1
const R_X86_64_PC32 = 2
const R_X86_64_PLT32 = 4
const R_X86_64_32 = 10
const R_X86_64_32S = 11

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_X86_64_NONE { return 0 }
  if kind == R_X86_64_64 { return 8 }
  if kind == R_X86_64_PC32 or kind == R_X86_64_PLT32 or kind == R_X86_64_32 or kind == R_X86_64_32S { return 4 }
  null
}

pure unsigned(value: Int, size: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_le(value, size) {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit in {size * 8} unsigned bits"))
  }
}

pure signed(value: Int, size: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_signed(value, size, "little") {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit in {size * 8} signed bits"))
  }
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  if kind == R_X86_64_NONE { return Ok(before) }
  if kind == R_X86_64_64 { return signed(absolute, 8) }
  if kind == R_X86_64_32 { return unsigned(absolute, 4) }
  if kind == R_X86_64_32S { return signed(absolute, 4) }
  signed(absolute - operands.place, 4)
}
