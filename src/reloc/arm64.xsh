##! AArch64 relocations (ELF for the Arm 64-bit Architecture, section 5.7).

use src.contracts.relocation

const R_AARCH64_NONE = 0
## The absolute 64-bit relocation, which fills a slot.
export const R_AARCH64_ABS64 = 257
const R_AARCH64_ABS32 = 258
const R_AARCH64_ABS16 = 259
const R_AARCH64_PREL64 = 260
const R_AARCH64_PREL32 = 261
const R_AARCH64_PREL16 = 262
const R_AARCH64_MOVW_UABS_G0 = 263
const R_AARCH64_MOVW_UABS_G0_NC = 264
const R_AARCH64_MOVW_UABS_G1 = 265
const R_AARCH64_MOVW_UABS_G1_NC = 266
const R_AARCH64_MOVW_UABS_G2 = 267
const R_AARCH64_MOVW_UABS_G2_NC = 268
const R_AARCH64_MOVW_UABS_G3 = 269
const R_AARCH64_MOVW_SABS_G0 = 270
const R_AARCH64_MOVW_SABS_G1 = 271
const R_AARCH64_MOVW_SABS_G2 = 272
const R_AARCH64_LD_PREL_LO19 = 273
const R_AARCH64_ADR_PREL_LO21 = 274
const R_AARCH64_ADR_PREL_PG_HI21 = 275
const R_AARCH64_ADR_PREL_PG_HI21_NC = 276
const R_AARCH64_ADD_ABS_LO12_NC = 277
const R_AARCH64_LDST8_ABS_LO12_NC = 278
const R_AARCH64_TSTBR14 = 279
const R_AARCH64_CONDBR19 = 280
const R_AARCH64_JUMP26 = 282
const R_AARCH64_CALL26 = 283
const R_AARCH64_LDST16_ABS_LO12_NC = 284
const R_AARCH64_LDST32_ABS_LO12_NC = 285
const R_AARCH64_LDST64_ABS_LO12_NC = 286
const R_AARCH64_MOVW_PREL_G0 = 287
const R_AARCH64_MOVW_PREL_G0_NC = 288
const R_AARCH64_MOVW_PREL_G1 = 289
const R_AARCH64_MOVW_PREL_G1_NC = 290
const R_AARCH64_MOVW_PREL_G2 = 291
const R_AARCH64_MOVW_PREL_G2_NC = 292
const R_AARCH64_MOVW_PREL_G3 = 293
const R_AARCH64_LDST128_ABS_LO12_NC = 299
const R_AARCH64_GOT_LD_PREL19 = 309
const R_AARCH64_ADR_GOT_PAGE = 311
const R_AARCH64_LD64_GOT_LO12_NC = 312

# Instruction bits that hold the immediate.
const ADR_IMMEDIATE = 1627389920
const IMMEDIATE_12 = 4193280
const IMMEDIATE_26 = 67108863
const IMMEDIATE_19 = 16777184
const IMMEDIATE_14 = 524256
const IMMEDIATE_16 = 2097120

# MOVN and MOVZ without sf, hw and Rd. Those three fields stay as the input has them.
const KEEP_MOVE_FIELDS = 2153775135
const MOVN_OPCODE = 310378496
const MOVZ_OPCODE = 1384120320

const SABS_TYPES = [R_AARCH64_MOVW_SABS_G0, R_AARCH64_MOVW_SABS_G1, R_AARCH64_MOVW_SABS_G2]
const FOUR_BYTE_TYPES = [
  R_AARCH64_ABS32, R_AARCH64_PREL32,
  R_AARCH64_MOVW_UABS_G0, R_AARCH64_MOVW_UABS_G0_NC, R_AARCH64_MOVW_UABS_G1, R_AARCH64_MOVW_UABS_G1_NC,
  R_AARCH64_MOVW_UABS_G2, R_AARCH64_MOVW_UABS_G2_NC, R_AARCH64_MOVW_UABS_G3,
  R_AARCH64_MOVW_SABS_G0, R_AARCH64_MOVW_SABS_G1, R_AARCH64_MOVW_SABS_G2,
  R_AARCH64_LD_PREL_LO19, R_AARCH64_ADR_PREL_LO21, R_AARCH64_ADR_PREL_PG_HI21, R_AARCH64_ADR_PREL_PG_HI21_NC,
  R_AARCH64_ADD_ABS_LO12_NC, R_AARCH64_LDST8_ABS_LO12_NC, R_AARCH64_TSTBR14, R_AARCH64_CONDBR19,
  R_AARCH64_JUMP26, R_AARCH64_CALL26,
  R_AARCH64_LDST16_ABS_LO12_NC, R_AARCH64_LDST32_ABS_LO12_NC, R_AARCH64_LDST64_ABS_LO12_NC, R_AARCH64_LDST128_ABS_LO12_NC,
  R_AARCH64_MOVW_PREL_G0, R_AARCH64_MOVW_PREL_G0_NC, R_AARCH64_MOVW_PREL_G1, R_AARCH64_MOVW_PREL_G1_NC,
  R_AARCH64_MOVW_PREL_G2, R_AARCH64_MOVW_PREL_G2_NC, R_AARCH64_MOVW_PREL_G3,
  R_AARCH64_GOT_LD_PREL19, R_AARCH64_ADR_GOT_PAGE, R_AARCH64_LD64_GOT_LO12_NC,
]

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_AARCH64_NONE { return 0 }
  if kind in [R_AARCH64_ABS64, R_AARCH64_PREL64] { return 8 }
  if kind in [R_AARCH64_ABS16, R_AARCH64_PREL16] { return 2 }
  if kind in FOUR_BYTE_TYPES { return 4 }
  null
}

## What S means for a relocation: the slot, for the three that go through the global offset table.
export pure reference(kind: Int) -> relocation.Reference {
  if kind in [R_AARCH64_GOT_LD_PREL19, R_AARCH64_ADR_GOT_PAGE, R_AARCH64_LD64_GOT_LO12_NC] { return relocation.Slot }
  relocation.Address
}

pure fits(value: Int, low: Int, high: Int) -> Bool {
  value >= low and value < high
}

pure out_of_range(value: Int, low: Int, high: Int) -> relocation.EncodeError {
  relocation.EncodeError.OutOfRange(message: f"{value} is not in [{low}, {high})")
}

pure misaligned(value: Int, alignment: Int) -> relocation.EncodeError {
  relocation.EncodeError.Misaligned(message: f"{value} is not a multiple of {alignment}")
}

pure packed(value: Int, size: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_le(value.word_and(1.word_shl(size * 8) - 1), size) {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit in {size} bytes"))
  }
}

pure packed_64(value: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_signed(value, 8, "little") {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: f"{value} does not fit in 64 bits"))
  }
}

pure instruction_word(word: Int) -> Result[Bytes, relocation.EncodeError] {
  match bytes.pack_le(word, 4) {
    Ok(field) => Ok(field)
    Err(_) => Err(relocation.EncodeError.OutOfRange(message: "instruction does not fit in 32 bits"))
  }
}

pure instruction(before: Bytes, mask: Int, immediate: Int) -> Result[Bytes, relocation.EncodeError] {
  let word = bytes.unpack_le(before, width: 4) ?? 0
  instruction_word(word.word_and(4294967295 - mask).word_or(immediate.word_and(mask)))
}

# Bits [shift+15:shift] of value in the immediate of a MOVZ, MOVK or MOVN, keeping the opcode.
pure move_wide(before: Bytes, value: Int, shift: Int) -> Result[Bytes, relocation.EncodeError] {
  instruction(before, IMMEDIATE_16, value.word_sar(shift).word_and(65535).word_shl(5))
}

# Turns the instruction into MOVZ for a value that is not negative and MOVN for one that is.
pure move_signed(before: Bytes, value: Int, shift: Int) -> Result[Bytes, relocation.EncodeError] {
  let word = bytes.unpack_le(before, width: 4) ?? 0
  let negative = value < 0
  let operand = if negative { -1 - value } else { value }
  let opcode = if negative { MOVN_OPCODE } else { MOVZ_OPCODE }
  instruction_word(word.word_and(KEEP_MOVE_FIELDS).word_or(opcode).word_or(operand.word_sar(shift).word_and(65535).word_shl(5)))
}

pure load_store_scale(kind: Int) -> Int {
  if kind == R_AARCH64_LDST16_ABS_LO12_NC { return 1 }
  if kind == R_AARCH64_LDST32_ABS_LO12_NC { return 2 }
  if kind == R_AARCH64_LDST64_ABS_LO12_NC or kind == R_AARCH64_LD64_GOT_LO12_NC { return 3 }
  if kind == R_AARCH64_LDST128_ABS_LO12_NC { return 4 }
  0
}

pure move_shift(kind: Int) -> Int {
  if kind in [R_AARCH64_MOVW_UABS_G1, R_AARCH64_MOVW_UABS_G1_NC, R_AARCH64_MOVW_SABS_G1, R_AARCH64_MOVW_PREL_G1, R_AARCH64_MOVW_PREL_G1_NC] { return 16 }
  if kind in [R_AARCH64_MOVW_UABS_G2, R_AARCH64_MOVW_UABS_G2_NC, R_AARCH64_MOVW_SABS_G2, R_AARCH64_MOVW_PREL_G2, R_AARCH64_MOVW_PREL_G2_NC] { return 32 }
  if kind in [R_AARCH64_MOVW_UABS_G3, R_AARCH64_MOVW_PREL_G3] { return 48 }
  0
}

# Absolute MOVZ/MOVK groups. Without _NC the value must be an unsigned number that fits through the group.
pure encode_absolute_move(kind: Int, before: Bytes, absolute: Int) -> Result[Bytes, relocation.EncodeError] {
  let shift = move_shift(kind)
  let checked = kind in [R_AARCH64_MOVW_UABS_G0, R_AARCH64_MOVW_UABS_G1, R_AARCH64_MOVW_UABS_G2]
  if checked and !fits(absolute, 0, 1.word_shl(shift + 16)) { return Err(out_of_range(absolute, 0, 1.word_shl(shift + 16))) }
  if kind in SABS_TYPES {
    let bound = 1.word_shl(shift + 16)
    if !fits(absolute, -bound, bound) { return Err(out_of_range(absolute, -bound, bound)) }
    return move_signed(before, absolute, shift)
  }
  move_wide(before, absolute, shift)
}

# PC-relative MOVZ/MOVN/MOVK groups. Without _NC the group's instruction becomes MOVZ or MOVN.
pure encode_relative_move(kind: Int, before: Bytes, distance: Int) -> Result[Bytes, relocation.EncodeError] {
  let shift = move_shift(kind)
  if kind in [R_AARCH64_MOVW_PREL_G0, R_AARCH64_MOVW_PREL_G1, R_AARCH64_MOVW_PREL_G2] {
    let bound = 1.word_shl(shift + 15)
    if !fits(distance, -bound, bound) { return Err(out_of_range(distance, -bound, bound)) }
    return move_signed(before, distance.word_sar(shift), 0)
  }
  move_wide(before, distance, shift)
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  let distance = absolute - operands.place
  if kind == R_AARCH64_NONE { return Ok(before) }
  if kind == R_AARCH64_ABS64 { return packed_64(absolute) }
  if kind == R_AARCH64_PREL64 { return packed_64(distance) }
  if kind == R_AARCH64_ABS32 {
    if !fits(absolute, -2147483648, 4294967296) { return Err(out_of_range(absolute, -2147483648, 4294967296)) }
    return packed(absolute, 4)
  }
  if kind == R_AARCH64_PREL32 {
    if !fits(distance, -2147483648, 4294967296) { return Err(out_of_range(distance, -2147483648, 4294967296)) }
    return packed(distance, 4)
  }
  if kind == R_AARCH64_ABS16 {
    if !fits(absolute, -32768, 65536) { return Err(out_of_range(absolute, -32768, 65536)) }
    return packed(absolute, 2)
  }
  if kind == R_AARCH64_PREL16 {
    if !fits(distance, -32768, 65536) { return Err(out_of_range(distance, -32768, 65536)) }
    return packed(distance, 2)
  }
  if kind in [R_AARCH64_MOVW_UABS_G0, R_AARCH64_MOVW_UABS_G0_NC, R_AARCH64_MOVW_UABS_G1, R_AARCH64_MOVW_UABS_G1_NC, R_AARCH64_MOVW_UABS_G2, R_AARCH64_MOVW_UABS_G2_NC, R_AARCH64_MOVW_UABS_G3, R_AARCH64_MOVW_SABS_G0, R_AARCH64_MOVW_SABS_G1, R_AARCH64_MOVW_SABS_G2] {
    return encode_absolute_move(kind, before, absolute)
  }
  if kind in [R_AARCH64_MOVW_PREL_G0, R_AARCH64_MOVW_PREL_G0_NC, R_AARCH64_MOVW_PREL_G1, R_AARCH64_MOVW_PREL_G1_NC, R_AARCH64_MOVW_PREL_G2, R_AARCH64_MOVW_PREL_G2_NC, R_AARCH64_MOVW_PREL_G3] {
    return encode_relative_move(kind, before, distance)
  }
  if kind in [R_AARCH64_ADR_PREL_PG_HI21, R_AARCH64_ADR_PREL_PG_HI21_NC, R_AARCH64_ADR_GOT_PAGE] {
    let pages = absolute.word_sar(12) - operands.place.word_sar(12)
    if kind == R_AARCH64_ADR_PREL_PG_HI21 and !fits(pages, -1048576, 1048576) { return Err(out_of_range(pages, -1048576, 1048576)) }
    return instruction(before, ADR_IMMEDIATE, pages.word_and(3).word_shl(29).word_or(pages.word_sar(2).word_and(524287).word_shl(5)))
  }
  if kind == R_AARCH64_ADR_PREL_LO21 {
    if !fits(distance, -1048576, 1048576) { return Err(out_of_range(distance, -1048576, 1048576)) }
    return instruction(before, ADR_IMMEDIATE, distance.word_and(3).word_shl(29).word_or(distance.word_sar(2).word_and(524287).word_shl(5)))
  }
  if kind == R_AARCH64_ADD_ABS_LO12_NC or kind == R_AARCH64_LDST8_ABS_LO12_NC { return instruction(before, IMMEDIATE_12, absolute.word_and(4095).word_shl(10)) }
  if kind in [R_AARCH64_LDST16_ABS_LO12_NC, R_AARCH64_LDST32_ABS_LO12_NC, R_AARCH64_LDST64_ABS_LO12_NC, R_AARCH64_LDST128_ABS_LO12_NC, R_AARCH64_LD64_GOT_LO12_NC] {
    let scale = load_store_scale(kind)
    if absolute.word_and(1.word_shl(scale) - 1) != 0 { return Err(misaligned(absolute, 1.word_shl(scale))) }
    return instruction(before, IMMEDIATE_12, absolute.word_and(4095).word_shr(scale).word_shl(10))
  }
  if kind in [R_AARCH64_CONDBR19, R_AARCH64_LD_PREL_LO19, R_AARCH64_GOT_LD_PREL19] {
    if distance.word_and(3) != 0 { return Err(misaligned(distance, 4)) }
    if !fits(distance, -1048576, 1048576) { return Err(out_of_range(distance, -1048576, 1048576)) }
    return instruction(before, IMMEDIATE_19, distance.word_sar(2).word_shl(5))
  }
  if kind == R_AARCH64_TSTBR14 {
    if distance.word_and(3) != 0 { return Err(misaligned(distance, 4)) }
    if !fits(distance, -32768, 32768) { return Err(out_of_range(distance, -32768, 32768)) }
    return instruction(before, IMMEDIATE_14, distance.word_sar(2).word_shl(5))
  }
  if distance.word_and(3) != 0 { return Err(misaligned(distance, 4)) }
  if !fits(distance, -134217728, 134217728) { return Err(out_of_range(distance, -134217728, 134217728)) }
  instruction(before, IMMEDIATE_26, distance.word_sar(2))
}
