##! AArch64 relocations (ELF for the Arm 64-bit Architecture, section 5.7).

use src.contracts.relocation

const R_AARCH64_NONE = 0
const R_AARCH64_ABS64 = 257
const R_AARCH64_ADR_PREL_PG_HI21 = 275
const R_AARCH64_ADD_ABS_LO12_NC = 277
const R_AARCH64_JUMP26 = 282
const R_AARCH64_CALL26 = 283
const R_AARCH64_LDST64_ABS_LO12_NC = 286

# Instruction bits that hold the immediate.
const ADR_IMMEDIATE = 1627389920
const IMMEDIATE_12 = 4193280
const IMMEDIATE_26 = 67108863

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_AARCH64_NONE { return 0 }
  if kind == R_AARCH64_ABS64 { return 8 }
  if kind in [R_AARCH64_ADR_PREL_PG_HI21, R_AARCH64_ADD_ABS_LO12_NC, R_AARCH64_JUMP26, R_AARCH64_CALL26, R_AARCH64_LDST64_ABS_LO12_NC] { return 4 }
  null
}

pure in_signed_range(value: Int, bits: Int) -> Bool {
  let bound = 1.word_shl(bits - 1)
  value >= -bound and value < bound
}

pure instruction(before: Bytes, mask: Int, immediate: Int) -> Result[Bytes, relocation.EncodeError] {
  let word = bytes.unpack_le(before, width: 4) ?? 0
  let patched = word.word_and(4294967295 - mask).word_or(immediate.word_and(mask))
  match bytes.pack_le(patched, 4) {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: "instruction does not fit in 32 bits"))
  }
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  if kind == R_AARCH64_NONE { return Ok(before) }
  if kind == R_AARCH64_ABS64 {
    return match bytes.pack_signed(absolute, 8, "little") {
      Ok(field) => Ok(field)
      Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{absolute} does not fit in 64 bits"))
    }
  }
  if kind == R_AARCH64_ADR_PREL_PG_HI21 {
    let pages = absolute.word_sar(12) - operands.place.word_sar(12)
    if !in_signed_range(pages, 21) { return Err(relocation.EncodeError.OutOfRange(message: f"page distance {pages} does not fit in 21 bits")) }
    return instruction(before, ADR_IMMEDIATE, pages.word_and(3).word_shl(29).word_or(pages.word_sar(2).word_and(524287).word_shl(5)))
  }
  if kind == R_AARCH64_ADD_ABS_LO12_NC { return instruction(before, IMMEDIATE_12, absolute.word_and(4095).word_shl(10)) }
  if kind == R_AARCH64_LDST64_ABS_LO12_NC {
    if absolute.word_and(7) != 0 { return Err(relocation.EncodeError.Misaligned(message: f"address {absolute} is not a multiple of 8")) }
    return instruction(before, IMMEDIATE_12, absolute.word_and(4095).word_shr(3).word_shl(10))
  }
  let distance = absolute - operands.place
  if distance.word_and(3) != 0 { return Err(relocation.EncodeError.Misaligned(message: f"branch distance {distance} is not a multiple of 4")) }
  if !in_signed_range(distance, 28) { return Err(relocation.EncodeError.OutOfRange(message: f"branch distance {distance} does not fit in 28 bits")) }
  instruction(before, IMMEDIATE_26, distance.word_sar(2))
}
