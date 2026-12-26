##! x86-64 relocations (System V ABI, AMD64 supplement, table 4.9).

use src.contracts.relocation

const R_X86_64_NONE = 0
## The absolute 64-bit relocation, which fills a slot.
export const R_X86_64_64 = 1
const R_X86_64_PC32 = 2
const R_X86_64_PLT32 = 4
const R_X86_64_GOTPCREL = 9
const R_X86_64_32 = 10
const R_X86_64_32S = 11
const R_X86_64_16 = 12
const R_X86_64_PC16 = 13
const R_X86_64_8 = 14
const R_X86_64_PC8 = 15
const R_X86_64_TLSGD = 19
const R_X86_64_PC64 = 24
const R_X86_64_GOTOFF64 = 25
const R_X86_64_GOTPC32 = 26
const R_X86_64_GOT64 = 27
const R_X86_64_GOTPCREL64 = 28
const R_X86_64_GOTPC64 = 29
const R_X86_64_PLTOFF64 = 31
const R_X86_64_SIZE32 = 32
const R_X86_64_SIZE64 = 33
const R_X86_64_GOTPCRELX = 41
const R_X86_64_REX_GOTPCRELX = 42
const R_X86_64_CODE_4_GOTPCRELX = 43
const R_X86_64_GOTPC32_TLSDESC = 34
const R_X86_64_TLSDESC_CALL = 35
## The dynamic relocation that fills a thread-local descriptor.
export const R_X86_64_TLSDESC = 36
## The 64-bit offset from the start of a thread-local block, which fills a general-dynamic slot.
export const R_X86_64_DTPOFF64 = 17
## The 64-bit offset from the thread pointer, which fills a thread-pointer slot.
export const R_X86_64_TPOFF64 = 18
const R_X86_64_DTPOFF32 = 21
const R_X86_64_TLSLD = 20
## The dynamic relocation that writes a module identifier into a local-dynamic block.
export const R_X86_64_DTPMOD64 = 16
const R_X86_64_GOTTPOFF = 22
const R_X86_64_TPOFF32 = 23

const SLOT_RELATIVE = [R_X86_64_GOTPCREL, R_X86_64_GOTPCRELX, R_X86_64_REX_GOTPCRELX, R_X86_64_CODE_4_GOTPCRELX, R_X86_64_GOTPCREL64]

## The size in bytes of the field a relocation patches, or null for a relocation that is not implemented.
export pure width(kind: Int) -> Int? {
  if kind == R_X86_64_NONE or kind == R_X86_64_TLSDESC_CALL { return 0 }
  if kind in [R_X86_64_64, R_X86_64_PC64, R_X86_64_GOT64, R_X86_64_GOTOFF64, R_X86_64_GOTPCREL64, R_X86_64_GOTPC64, R_X86_64_PLTOFF64, R_X86_64_SIZE64, R_X86_64_DTPMOD64, R_X86_64_DTPOFF64, R_X86_64_TPOFF64] { return 8 }
  if kind in [R_X86_64_GOTPCREL, R_X86_64_GOTPCRELX, R_X86_64_REX_GOTPCRELX, R_X86_64_CODE_4_GOTPCRELX, R_X86_64_GOTPC32, R_X86_64_SIZE32, R_X86_64_TLSGD, R_X86_64_TLSLD, R_X86_64_DTPOFF32, R_X86_64_TPOFF32, R_X86_64_GOTTPOFF, R_X86_64_GOTPC32_TLSDESC] { return 4 }
  if kind == R_X86_64_16 or kind == R_X86_64_PC16 { return 2 }
  if kind == R_X86_64_8 or kind == R_X86_64_PC8 { return 1 }
  if kind == R_X86_64_PC32 or kind == R_X86_64_PLT32 or kind == R_X86_64_32 or kind == R_X86_64_32S { return 4 }
  null
}

## Whether a call or jump through a symbol goes through the procedure linkage table when the symbol is not defined here.
export pure call_through_plt(kind: Int) -> Bool {
  kind == R_X86_64_PLT32 or kind == R_X86_64_PLTOFF64
}

## The ABI name of a relocation kind.
export pure name(kind: Int) -> Str {
  if kind == R_X86_64_NONE { return "R_X86_64_NONE" }
  if kind == R_X86_64_64 { return "R_X86_64_64" }
  if kind == R_X86_64_PC32 { return "R_X86_64_PC32" }
  if kind == R_X86_64_PLT32 { return "R_X86_64_PLT32" }
  if kind == R_X86_64_GOTPCREL { return "R_X86_64_GOTPCREL" }
  if kind == R_X86_64_32 { return "R_X86_64_32" }
  if kind == R_X86_64_32S { return "R_X86_64_32S" }
  if kind == R_X86_64_16 { return "R_X86_64_16" }
  if kind == R_X86_64_PC16 { return "R_X86_64_PC16" }
  if kind == R_X86_64_8 { return "R_X86_64_8" }
  if kind == R_X86_64_PC8 { return "R_X86_64_PC8" }
  if kind == R_X86_64_PC64 { return "R_X86_64_PC64" }
  if kind == R_X86_64_GOTOFF64 { return "R_X86_64_GOTOFF64" }
  if kind == R_X86_64_GOTPC32 { return "R_X86_64_GOTPC32" }
  if kind == R_X86_64_GOTPCREL64 { return "R_X86_64_GOTPCREL64" }
  if kind == R_X86_64_GOTPC64 { return "R_X86_64_GOTPC64" }
  if kind == R_X86_64_GOTPCRELX { return "R_X86_64_GOTPCRELX" }
  if kind == R_X86_64_REX_GOTPCRELX { return "R_X86_64_REX_GOTPCRELX" }
  if kind == R_X86_64_CODE_4_GOTPCRELX { return "R_X86_64_CODE_4_GOTPCRELX" }
  if kind == R_X86_64_SIZE32 { return "R_X86_64_SIZE32" }
  if kind == R_X86_64_SIZE64 { return "R_X86_64_SIZE64" }
  if kind == R_X86_64_GOTPC32_TLSDESC { return "R_X86_64_GOTPC32_TLSDESC" }
  if kind == R_X86_64_TLSDESC_CALL { return "R_X86_64_TLSDESC_CALL" }
  if kind == R_X86_64_TLSDESC { return "R_X86_64_TLSDESC" }
  if kind == R_X86_64_DTPOFF64 { return "R_X86_64_DTPOFF64" }
  if kind == R_X86_64_TPOFF64 { return "R_X86_64_TPOFF64" }
  if kind == R_X86_64_DTPOFF32 { return "R_X86_64_DTPOFF32" }
  if kind == R_X86_64_TLSLD { return "R_X86_64_TLSLD" }
  if kind == R_X86_64_DTPMOD64 { return "R_X86_64_DTPMOD64" }
  if kind == R_X86_64_GOTTPOFF { return "R_X86_64_GOTTPOFF" }
  if kind == R_X86_64_TPOFF32 { return "R_X86_64_TPOFF32" }
  f"unknown (0x{kind})"
}

## What S means for a relocation. PLT32 is a direct call: the symbol is defined in a static output.
export pure reference(kind: Int) -> relocation.Reference {
  if kind in SLOT_RELATIVE { return relocation.Slot }
  if kind == R_X86_64_GOT64 { return relocation.SlotOffset }
  if kind == R_X86_64_TLSGD { return relocation.TlsGd }
  if kind == R_X86_64_TLSLD { return relocation.ModuleSlot }
  if kind == R_X86_64_GOTPC32_TLSDESC { return relocation.Descriptor }
  if kind in [R_X86_64_GOTPC32, R_X86_64_GOTPC64] { return relocation.GotBase }
  if kind == R_X86_64_GOTOFF64 or kind == R_X86_64_PLTOFF64 { return relocation.GotOffset }
  if kind == R_X86_64_GOTTPOFF { return relocation.TpSlot }
  if kind in [R_X86_64_TPOFF32, R_X86_64_TPOFF64] { return relocation.TpOffset }
  if kind in [R_X86_64_DTPOFF32, R_X86_64_DTPOFF64] { return relocation.DtpOffset }
  if kind in [R_X86_64_SIZE32, R_X86_64_SIZE64] { return relocation.SymbolSize }
  relocation.Address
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

## The bytes before a relaxable GOT load's operand field, rewritten to the direct form, or null for another instruction.
## context holds the three bytes before the field.
export pure relax_got_prefix(kind: Int, context: Bytes) -> Bytes? {
  if context.len() < 3 { return null }
  let first = context.byte_at(1) ?? -1
  let second = context.byte_at(2) ?? -1
  if kind == R_X86_64_GOTPCRELX {
    if first == 255 and second == 21 { return b"\x40\xe8" }
    if first == 255 and second == 37 { return b"\x40\xe9" }
    return null
  }
  if kind == R_X86_64_REX_GOTPCRELX or kind == R_X86_64_CODE_4_GOTPCRELX {
    let rex = context.byte_at(0) ?? -1
    if (rex == 72 or rex == 76) and first == 139 and second.word_and(199) == 5 {
      match bytes.from_ints([rex, 141, second]) {
        Ok(data) => return data
        Err(_) => return null
      }
    }
  }
  null
}

## The number of bytes before the field that a rewritten GOT load replaces.
export pure relax_got_prefix_len(kind: Int) -> Int {
  if kind == R_X86_64_GOTPCRELX { 2 } else { 3 }
}

## Computes the patched field. before holds the field's width(kind) bytes from the input section.
export pure encode(kind: Int, before: Bytes, operands: relocation.Operands) -> Result[Bytes, relocation.EncodeError] {
  let absolute = operands.symbol + operands.addend
  if kind == R_X86_64_NONE { return Ok(before) }
  if kind in [R_X86_64_64, R_X86_64_GOT64, R_X86_64_GOTOFF64, R_X86_64_PLTOFF64, R_X86_64_SIZE64, R_X86_64_DTPMOD64, R_X86_64_TPOFF64, R_X86_64_DTPOFF64] { return signed(absolute, 8) }
  if kind == R_X86_64_SIZE32 { return unsigned(absolute, 4) }
  if kind == R_X86_64_TPOFF32 or kind == R_X86_64_DTPOFF32 { return signed(absolute, 4) }
  if kind == R_X86_64_32 { return unsigned(absolute, 4) }
  if kind == R_X86_64_32S { return signed(absolute, 4) }
  if kind == R_X86_64_16 { return unsigned(absolute, 2) }
  if kind == R_X86_64_8 { return unsigned(absolute, 1) }
  if kind == R_X86_64_PC8 { return signed(absolute - operands.place, 1) }
  if kind == R_X86_64_PC16 { return signed(absolute - operands.place, 2) }
  if kind in [R_X86_64_PC64, R_X86_64_GOTPCREL64, R_X86_64_GOTPC64] { return signed(absolute - operands.place, 8) }
  if kind == R_X86_64_PLT32 and operands.weak_undefined { return unsigned((absolute - operands.place).word_and(4294967295), 4) }
  signed(absolute - operands.place, 4)
}
