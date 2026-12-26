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
## The relative branch without link.
export const R_AARCH64_JUMP26 = 282
## The relative branch with link.
export const R_AARCH64_CALL26 = 283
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
const R_AARCH64_PLT32 = 314
const R_AARCH64_GOTPCREL32 = 315
const R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21 = 541
const R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC = 542
const R_AARCH64_TLSLE_MOVW_TPREL_G2 = 544
const R_AARCH64_TLSLE_MOVW_TPREL_G1 = 545
const R_AARCH64_TLSLE_MOVW_TPREL_G1_NC = 546
const R_AARCH64_TLSLE_MOVW_TPREL_G0 = 547
const R_AARCH64_TLSLE_MOVW_TPREL_G0_NC = 548
const R_AARCH64_TLSLE_ADD_TPREL_HI12 = 549
const R_AARCH64_TLSLE_ADD_TPREL_LO12 = 550
const R_AARCH64_TLSLE_ADD_TPREL_LO12_NC = 551
const R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC = 553
const R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC = 555
const R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC = 557
const R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC = 559
const R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC = 571
## The page of a thread-local descriptor's address.
export const R_AARCH64_TLSDESC_ADR_PAGE21 = 562
## The descriptor load's low 12 bits.
export const R_AARCH64_TLSDESC_LD64_LO12 = 563
## The descriptor's low 12 bits added to its page.
export const R_AARCH64_TLSDESC_ADD_LO12 = 564
## The descriptor call, which has no field to patch.
export const R_AARCH64_TLSDESC_CALL = 569
## The dynamic relocation that fills a thread-local descriptor.
export const R_AARCH64_TLSDESC = 1031
## The 64-bit offset from the start of a thread-local block, which fills a general-dynamic slot.
export const R_AARCH64_TLS_DTPREL64 = 1029
## The 64-bit offset from the thread pointer, which fills a thread-pointer slot.
export const R_AARCH64_TLS_TPREL64 = 1030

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

const ADR_OPCODE = 268435456
const NOP_INSTRUCTION = 3573751839
const ADD_X_MASK = 4286578688
const ADD_X = 2432696320
const SABS_TYPES = [R_AARCH64_MOVW_SABS_G0, R_AARCH64_MOVW_SABS_G1, R_AARCH64_MOVW_SABS_G2]
const EIGHT_BYTE_TYPES = [R_AARCH64_ABS64, R_AARCH64_PREL64, R_AARCH64_TLS_DTPREL64, R_AARCH64_TLS_TPREL64]
const TWO_BYTE_TYPES = [R_AARCH64_ABS16, R_AARCH64_PREL16]
const SLOT_TYPES = [R_AARCH64_GOT_LD_PREL19, R_AARCH64_ADR_GOT_PAGE, R_AARCH64_LD64_GOT_LO12_NC, R_AARCH64_GOTPCREL32]
const DESCRIPTOR_TYPES = [R_AARCH64_TLSDESC_ADR_PAGE21, R_AARCH64_TLSDESC_LD64_LO12, R_AARCH64_TLSDESC_ADD_LO12]
const TP_SLOT_TYPES = [R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21, R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC]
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
  R_AARCH64_GOT_LD_PREL19, R_AARCH64_ADR_GOT_PAGE, R_AARCH64_LD64_GOT_LO12_NC, R_AARCH64_PLT32, R_AARCH64_GOTPCREL32,
  R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21, R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC,
  R_AARCH64_TLSLE_MOVW_TPREL_G2, R_AARCH64_TLSLE_MOVW_TPREL_G1, R_AARCH64_TLSLE_MOVW_TPREL_G1_NC,
  R_AARCH64_TLSLE_MOVW_TPREL_G0, R_AARCH64_TLSLE_MOVW_TPREL_G0_NC,
  R_AARCH64_TLSLE_ADD_TPREL_HI12, R_AARCH64_TLSLE_ADD_TPREL_LO12, R_AARCH64_TLSLE_ADD_TPREL_LO12_NC,
  R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC,
  R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC,
  R_AARCH64_TLSDESC_ADR_PAGE21, R_AARCH64_TLSDESC_LD64_LO12, R_AARCH64_TLSDESC_ADD_LO12,
]
const THREAD_POINTER_MOVES = [
  R_AARCH64_TLSLE_MOVW_TPREL_G2, R_AARCH64_TLSLE_MOVW_TPREL_G1, R_AARCH64_TLSLE_MOVW_TPREL_G1_NC,
  R_AARCH64_TLSLE_MOVW_TPREL_G0, R_AARCH64_TLSLE_MOVW_TPREL_G0_NC,
]
# Every relocation whose operand is a distance from the thread pointer or, for DTPREL64, from the block's start.
const THREAD_OFFSETS = [
  R_AARCH64_TLS_DTPREL64, R_AARCH64_TLS_TPREL64,
  R_AARCH64_TLSLE_MOVW_TPREL_G2, R_AARCH64_TLSLE_MOVW_TPREL_G1, R_AARCH64_TLSLE_MOVW_TPREL_G1_NC,
  R_AARCH64_TLSLE_MOVW_TPREL_G0, R_AARCH64_TLSLE_MOVW_TPREL_G0_NC,
  R_AARCH64_TLSLE_ADD_TPREL_HI12, R_AARCH64_TLSLE_ADD_TPREL_LO12, R_AARCH64_TLSLE_ADD_TPREL_LO12_NC,
  R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC,
  R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC, R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC,
]

## The ABI name of a relocation kind.
export pure name(kind: Int) -> Str {
  if kind == R_AARCH64_NONE { return "R_AARCH64_NONE" }
  if kind == R_AARCH64_ABS64 { return "R_AARCH64_ABS64" }
  if kind == R_AARCH64_ABS32 { return "R_AARCH64_ABS32" }
  if kind == R_AARCH64_ABS16 { return "R_AARCH64_ABS16" }
  if kind == R_AARCH64_PREL64 { return "R_AARCH64_PREL64" }
  if kind == R_AARCH64_PREL32 { return "R_AARCH64_PREL32" }
  if kind == R_AARCH64_PREL16 { return "R_AARCH64_PREL16" }
  if kind == R_AARCH64_MOVW_UABS_G0 { return "R_AARCH64_MOVW_UABS_G0" }
  if kind == R_AARCH64_MOVW_UABS_G0_NC { return "R_AARCH64_MOVW_UABS_G0_NC" }
  if kind == R_AARCH64_MOVW_UABS_G1 { return "R_AARCH64_MOVW_UABS_G1" }
  if kind == R_AARCH64_MOVW_UABS_G1_NC { return "R_AARCH64_MOVW_UABS_G1_NC" }
  if kind == R_AARCH64_MOVW_UABS_G2 { return "R_AARCH64_MOVW_UABS_G2" }
  if kind == R_AARCH64_MOVW_UABS_G2_NC { return "R_AARCH64_MOVW_UABS_G2_NC" }
  if kind == R_AARCH64_MOVW_UABS_G3 { return "R_AARCH64_MOVW_UABS_G3" }
  if kind == R_AARCH64_MOVW_SABS_G0 { return "R_AARCH64_MOVW_SABS_G0" }
  if kind == R_AARCH64_MOVW_SABS_G1 { return "R_AARCH64_MOVW_SABS_G1" }
  if kind == R_AARCH64_MOVW_SABS_G2 { return "R_AARCH64_MOVW_SABS_G2" }
  if kind == R_AARCH64_LD_PREL_LO19 { return "R_AARCH64_LD_PREL_LO19" }
  if kind == R_AARCH64_ADR_PREL_LO21 { return "R_AARCH64_ADR_PREL_LO21" }
  if kind == R_AARCH64_ADR_PREL_PG_HI21 { return "R_AARCH64_ADR_PREL_PG_HI21" }
  if kind == R_AARCH64_ADR_PREL_PG_HI21_NC { return "R_AARCH64_ADR_PREL_PG_HI21_NC" }
  if kind == R_AARCH64_ADD_ABS_LO12_NC { return "R_AARCH64_ADD_ABS_LO12_NC" }
  if kind == R_AARCH64_LDST8_ABS_LO12_NC { return "R_AARCH64_LDST8_ABS_LO12_NC" }
  if kind == R_AARCH64_TSTBR14 { return "R_AARCH64_TSTBR14" }
  if kind == R_AARCH64_CONDBR19 { return "R_AARCH64_CONDBR19" }
  if kind == R_AARCH64_JUMP26 { return "R_AARCH64_JUMP26" }
  if kind == R_AARCH64_CALL26 { return "R_AARCH64_CALL26" }
  if kind == R_AARCH64_LDST16_ABS_LO12_NC { return "R_AARCH64_LDST16_ABS_LO12_NC" }
  if kind == R_AARCH64_LDST32_ABS_LO12_NC { return "R_AARCH64_LDST32_ABS_LO12_NC" }
  if kind == R_AARCH64_LDST64_ABS_LO12_NC { return "R_AARCH64_LDST64_ABS_LO12_NC" }
  if kind == R_AARCH64_MOVW_PREL_G0 { return "R_AARCH64_MOVW_PREL_G0" }
  if kind == R_AARCH64_MOVW_PREL_G0_NC { return "R_AARCH64_MOVW_PREL_G0_NC" }
  if kind == R_AARCH64_MOVW_PREL_G1 { return "R_AARCH64_MOVW_PREL_G1" }
  if kind == R_AARCH64_MOVW_PREL_G1_NC { return "R_AARCH64_MOVW_PREL_G1_NC" }
  if kind == R_AARCH64_MOVW_PREL_G2 { return "R_AARCH64_MOVW_PREL_G2" }
  if kind == R_AARCH64_MOVW_PREL_G2_NC { return "R_AARCH64_MOVW_PREL_G2_NC" }
  if kind == R_AARCH64_MOVW_PREL_G3 { return "R_AARCH64_MOVW_PREL_G3" }
  if kind == R_AARCH64_LDST128_ABS_LO12_NC { return "R_AARCH64_LDST128_ABS_LO12_NC" }
  if kind == R_AARCH64_GOT_LD_PREL19 { return "R_AARCH64_GOT_LD_PREL19" }
  if kind == R_AARCH64_ADR_GOT_PAGE { return "R_AARCH64_ADR_GOT_PAGE" }
  if kind == R_AARCH64_LD64_GOT_LO12_NC { return "R_AARCH64_LD64_GOT_LO12_NC" }
  if kind == R_AARCH64_PLT32 { return "R_AARCH64_PLT32" }
  if kind == R_AARCH64_GOTPCREL32 { return "R_AARCH64_GOTPCREL32" }
  if kind == R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21 { return "R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21" }
  if kind == R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC { return "R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G2 { return "R_AARCH64_TLSLE_MOVW_TPREL_G2" }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G1 { return "R_AARCH64_TLSLE_MOVW_TPREL_G1" }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G1_NC { return "R_AARCH64_TLSLE_MOVW_TPREL_G1_NC" }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G0 { return "R_AARCH64_TLSLE_MOVW_TPREL_G0" }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G0_NC { return "R_AARCH64_TLSLE_MOVW_TPREL_G0_NC" }
  if kind == R_AARCH64_TLSLE_ADD_TPREL_HI12 { return "R_AARCH64_TLSLE_ADD_TPREL_HI12" }
  if kind == R_AARCH64_TLSLE_ADD_TPREL_LO12 { return "R_AARCH64_TLSLE_ADD_TPREL_LO12" }
  if kind == R_AARCH64_TLSLE_ADD_TPREL_LO12_NC { return "R_AARCH64_TLSLE_ADD_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST8_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC { return "R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC" }
  if kind == R_AARCH64_TLSDESC_ADR_PAGE21 { return "R_AARCH64_TLSDESC_ADR_PAGE21" }
  if kind == R_AARCH64_TLSDESC_LD64_LO12 { return "R_AARCH64_TLSDESC_LD64_LO12" }
  if kind == R_AARCH64_TLSDESC_ADD_LO12 { return "R_AARCH64_TLSDESC_ADD_LO12" }
  if kind == R_AARCH64_TLSDESC_CALL { return "R_AARCH64_TLSDESC_CALL" }
  if kind == R_AARCH64_TLSDESC { return "R_AARCH64_TLSDESC" }
  if kind == R_AARCH64_TLS_DTPREL64 { return "R_AARCH64_TLS_DTPREL64" }
  if kind == R_AARCH64_TLS_TPREL64 { return "R_AARCH64_TLS_TPREL64" }
  f"unknown (0x{kind})"
}

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_AARCH64_CALL26 or kind == R_AARCH64_JUMP26 { return 4 }
  if kind == R_AARCH64_NONE or kind == R_AARCH64_TLSDESC_CALL { return 0 }
  if kind in EIGHT_BYTE_TYPES { return 8 }
  if kind in TWO_BYTE_TYPES { return 2 }
  if kind in FOUR_BYTE_TYPES { return 4 }
  null
}

## Whether a branch goes through the procedure linkage table when its target is not defined here.
export pure call_through_plt(kind: Int) -> Bool {
  kind == R_AARCH64_CALL26 or kind == R_AARCH64_JUMP26 or kind == R_AARCH64_PLT32
}

## What S means for a relocation: the slot, for the three that go through the global offset table; the thread-pointer
## slot or offset for thread-local storage.
export pure reference(kind: Int) -> relocation.Reference {
  if kind < R_AARCH64_GOT_LD_PREL19 or (kind > R_AARCH64_GOTPCREL32 and kind < R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21) or (kind > R_AARCH64_TLSDESC_CALL and kind != R_AARCH64_TLS_DTPREL64 and kind != R_AARCH64_TLS_TPREL64) {
    return relocation.Address
  }
  if kind in SLOT_TYPES { return relocation.Slot }
  if kind in DESCRIPTOR_TYPES { return relocation.Descriptor }
  if kind in TP_SLOT_TYPES { return relocation.TpSlot }
  if kind == R_AARCH64_TLS_DTPREL64 { return relocation.DtpOffset }
  if kind in THREAD_OFFSETS { return relocation.TpOffset }
  relocation.Address
}

pure fits(value: Int, low: Int, high: Int) -> Bool {
  value >= low and value < high
}

pure out_of_range(value: Int, low: Int, high: Int) -> relocation.EncodeError {
  relocation.EncodeError.OutOfRange(message: f"{value} does not fit: outside the range [{low}, {high})")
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
  if kind == R_AARCH64_LDST64_ABS_LO12_NC or kind == R_AARCH64_LD64_GOT_LO12_NC or kind == R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC or kind == R_AARCH64_TLSDESC_LD64_LO12 { return 3 }
  if kind == R_AARCH64_LDST128_ABS_LO12_NC { return 4 }
  0
}

pure thread_access_scale(kind: Int) -> Int {
  if kind == R_AARCH64_TLSLE_LDST16_TPREL_LO12_NC { return 1 }
  if kind == R_AARCH64_TLSLE_LDST32_TPREL_LO12_NC { return 2 }
  if kind == R_AARCH64_TLSLE_LDST64_TPREL_LO12_NC { return 3 }
  if kind == R_AARCH64_TLSLE_LDST128_TPREL_LO12_NC { return 4 }
  0
}

pure thread_move_shift(kind: Int) -> Int {
  if kind in [R_AARCH64_TLSLE_MOVW_TPREL_G1, R_AARCH64_TLSLE_MOVW_TPREL_G1_NC] { return 16 }
  if kind == R_AARCH64_TLSLE_MOVW_TPREL_G2 { return 32 }
  0
}

# The offset from the thread pointer in a MOVZ, MOVN or MOVK. Without _NC the group is the last one and the offset must
# fit through it; the instruction becomes MOVZ or MOVN by the sign.
pure encode_thread_move(kind: Int, before: Bytes, offset: Int) -> Result[Bytes, relocation.EncodeError] {
  let shift = thread_move_shift(kind)
  if kind in [R_AARCH64_TLSLE_MOVW_TPREL_G0_NC, R_AARCH64_TLSLE_MOVW_TPREL_G1_NC] { return move_wide(before, offset, shift) }
  let bound = 1.word_shl(shift + 15)
  if !fits(offset, -bound, bound) { return Err(out_of_range(offset, -bound, bound)) }
  move_signed(before, offset.word_sar(shift), 0)
}

# The local-exec forms that put an offset from the thread pointer into an immediate.
pure encode_thread_offset(kind: Int, before: Bytes, offset: Int) -> Result[Bytes, relocation.EncodeError] {
  if kind == R_AARCH64_TLS_TPREL64 or kind == R_AARCH64_TLS_DTPREL64 { return packed_64(offset) }
  if kind in THREAD_POINTER_MOVES { return encode_thread_move(kind, before, offset) }
  if kind == R_AARCH64_TLSLE_ADD_TPREL_HI12 {
    if !fits(offset, 0, 16777216) { return Err(out_of_range(offset, 0, 16777216)) }
    return instruction(before, IMMEDIATE_12, offset.word_shr(12).word_and(4095).word_shl(10))
  }
  if kind == R_AARCH64_TLSLE_ADD_TPREL_LO12 and !fits(offset, 0, 4096) { return Err(out_of_range(offset, 0, 4096)) }
  instruction(before, IMMEDIATE_12, offset.word_and(4095).word_shr(thread_access_scale(kind)).word_shl(10))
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

pure adrp_word(word: Int) -> Bool {
  word.word_shr(24).word_and(159) == 144
}

pure ldr_word(word: Int) -> Bool {
  word.word_shr(20).word_and(4092) == 3988
}

## The ADRP and ADD instructions that replace an ADRP+LDR pair loading a link-time constant address, or null for another pair.
export pure relax_got_pair(adrp: Bytes, ldr: Bytes, target: Int, place: Int) -> Result[Bytes?, relocation.EncodeError] {
  if adrp.len() < 4 or ldr.len() < 4 { return Ok(null) }
  let high_word = bytes.unpack_le(adrp, width: 4) ?? 0
  let low_word = bytes.unpack_le(ldr, width: 4) ?? 0
  if !adrp_word(high_word) or !ldr_word(low_word) { return Ok(null) }
  let register = high_word.word_and(31)
  let rn = low_word.word_shr(5).word_and(31)
  let rt = low_word.word_and(31)
  if register != rn or rn != rt { return Ok(null) }
  let pages = target.word_sar(12) - place.word_sar(12)
  if !fits(pages, -1048576, 1048576) { return Err(out_of_range(pages, -1048576, 1048576)) }
  let high = instruction(adrp, ADR_IMMEDIATE, pages.word_and(3).word_shl(29).word_or(pages.word_sar(2).word_and(524287).word_shl(5)))?
  let add = 2432696320.word_or(register.word_shl(5)).word_or(register).word_or(target.word_and(4095).word_shl(10))
  let low = instruction_word(add)?
  Ok(bytes.concat([high, low]))
}

## The NOP and ADR instructions that replace an ADRP+ADD pair whose target is within the ADR range, or null for another pair.
export pure relax_address_pair(adrp: Bytes, add: Bytes, target: Int, place: Int) -> Result[Bytes?, relocation.EncodeError] {
  if adrp.len() < 4 or add.len() < 4 { return Ok(null) }
  let high_word = bytes.unpack_le(adrp, width: 4) ?? 0
  let low_word = bytes.unpack_le(add, width: 4) ?? 0
  if !adrp_word(high_word) or low_word.word_and(ADD_X_MASK) != ADD_X { return Ok(null) }
  let register = high_word.word_and(31)
  if low_word.word_shr(5).word_and(31) != register or low_word.word_and(31) != register { return Ok(null) }
  let distance = target - (place + 4)
  if !fits(distance, -1048576, 1048576) { return Ok(null) }
  let opcode = instruction_word(ADR_OPCODE + register)?
  let patched = instruction(opcode, ADR_IMMEDIATE, distance.word_and(3).word_shl(29).word_or(distance.word_sar(2).word_and(524287).word_shl(5)))?
  Ok(bytes.concat([instruction_word(NOP_INSTRUCTION)?, patched]))
}

## Whether a relocation is a direct branch that a range extension thunk can replace.
export pure branch(kind: Int) -> Bool {
  kind == R_AARCH64_CALL26 or kind == R_AARCH64_JUMP26
}

## The 12-byte stub that branches from an entry at place to target: adrp x16; add x16, x16, lo; br x16.
export pure thunk_entry(target: Int, place: Int) -> Result[Bytes, relocation.EncodeError] {
  let operands = relocation.Operands(symbol: target, addend: 0, place: place)
  match encode(R_AARCH64_ADR_PREL_PG_HI21, bytes.from_ints([16, 0, 0, 144]) ?? b"", operands) {
    Ok(adrp) => {
      match encode(R_AARCH64_ADD_ABS_LO12_NC, bytes.from_ints([16, 2, 0, 145]) ?? b"", operands) {
        Ok(add) => Ok(bytes.concat([adrp, add, bytes.from_ints([0, 2, 31, 214]) ?? b""]))
        Err(problem) => Err(problem)
      }
    }
    Err(problem) => Err(problem)
  }
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  let distance = absolute - operands.place
  if kind == R_AARCH64_CALL26 or kind == R_AARCH64_JUMP26 {
    if operands.weak_undefined { return instruction_word(3573751839) }
    if distance.word_and(3) != 0 { return Err(misaligned(distance, 4)) }
    if !fits(distance, -134217728, 134217728) { return Err(out_of_range(distance, -134217728, 134217728)) }
    return instruction(before, IMMEDIATE_26, distance.word_sar(2))
  }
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
  if kind == R_AARCH64_PLT32 or kind == R_AARCH64_GOTPCREL32 {
    if !fits(distance, -2147483648, 2147483648) { return Err(out_of_range(distance, -2147483648, 2147483648)) }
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
  if kind in THREAD_OFFSETS { return encode_thread_offset(kind, before, absolute) }
  if kind in [R_AARCH64_ADR_PREL_PG_HI21, R_AARCH64_ADR_PREL_PG_HI21_NC, R_AARCH64_ADR_GOT_PAGE, R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21, R_AARCH64_TLSDESC_ADR_PAGE21] {
    let pages = absolute.word_sar(12) - operands.place.word_sar(12)
    if (kind == R_AARCH64_ADR_PREL_PG_HI21 or kind == R_AARCH64_TLSIE_ADR_GOTTPREL_PAGE21 or kind == R_AARCH64_TLSDESC_ADR_PAGE21) and !fits(pages, -1048576, 1048576) { return Err(out_of_range(pages, -1048576, 1048576)) }
    return instruction(before, ADR_IMMEDIATE, pages.word_and(3).word_shl(29).word_or(pages.word_sar(2).word_and(524287).word_shl(5)))
  }
  if kind == R_AARCH64_ADR_PREL_LO21 {
    if !fits(distance, -1048576, 1048576) { return Err(out_of_range(distance, -1048576, 1048576)) }
    return instruction(before, ADR_IMMEDIATE, distance.word_and(3).word_shl(29).word_or(distance.word_sar(2).word_and(524287).word_shl(5)))
  }
  if kind == R_AARCH64_ADD_ABS_LO12_NC or kind == R_AARCH64_LDST8_ABS_LO12_NC or kind == R_AARCH64_TLSDESC_ADD_LO12 { return instruction(before, IMMEDIATE_12, absolute.word_and(4095).word_shl(10)) }
  if kind in [R_AARCH64_LDST16_ABS_LO12_NC, R_AARCH64_LDST32_ABS_LO12_NC, R_AARCH64_LDST64_ABS_LO12_NC, R_AARCH64_LDST128_ABS_LO12_NC, R_AARCH64_LD64_GOT_LO12_NC, R_AARCH64_TLSIE_LD64_GOTTPREL_LO12_NC, R_AARCH64_TLSDESC_LD64_LO12] {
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
  if operands.weak_undefined and (kind == R_AARCH64_CALL26 or kind == R_AARCH64_JUMP26) { return instruction_word(3573751839) }
  if distance.word_and(3) != 0 { return Err(misaligned(distance, 4)) }
  if !fits(distance, -134217728, 134217728) { return Err(out_of_range(distance, -134217728, 134217728)) }
  instruction(before, IMMEDIATE_26, distance.word_sar(2))
}
