##! Thread-local access sequences that a static executable rewrites in place. The output is the main program, so every
##! thread-local symbol's offset from the thread pointer is known at link time, and the general-dynamic, local-dynamic,
##! initial-exec and descriptor sequences of the compiler are replaced by local-exec code of the same length.
##! Each rewrite checks the instructions it replaces: a sequence the compiler would not emit is refused, not patched.

use src.contracts.object
use src.contracts.request

## Why a sequence is not rewritten.
export error Rejected = Sequence(message: Str) | OutOfRange(message: Str)

## What a rewrite needs of the layout: the thread pointer, and the start of the thread-local block.
export type Frame = {thread_pointer: Int, block_start: Int}

## Bytes to write from start on, and how many relocations after the one rewritten the bytes absorb.
export type Patch = {start: Int, contents: Bytes, absorbed: Int}

const AMD64_PC32 = 2
const AMD64_PLT32 = 4
const AMD64_GOTPCREL = 9
const AMD64_TLSGD = 19
const AMD64_TLSLD = 20
const AMD64_GOTTPOFF = 22
const AMD64_PLTOFF64 = 31
const AMD64_GOTPC32_TLSDESC = 34
const AMD64_TLSDESC_CALL = 35
const AMD64_GOTPCRELX = 41

const ARM64_CALL26 = 283
const ARM64_TLSGD_ADR_PAGE21 = 513
const ARM64_TLSGD_ADD_LO12_NC = 514
const ARM64_TLSDESC_ADR_PAGE21 = 562
const ARM64_TLSDESC_LD64_LO12 = 563
const ARM64_TLSDESC_ADD_LO12 = 564
const ARM64_TLSDESC_CALL = 569
const ARM64_NONE = 0
const ARM64_TLSLE_MOVW_TPREL_G1 = 545
const ARM64_TLSLE_MOVW_TPREL_G0_NC = 548
const ARM64_TLSLE_ADD_TPREL_HI12 = 549
const ARM64_TLSLE_ADD_TPREL_LO12_NC = 551

# The opcode bytes of x86-64 instructions.
const MOV_LOAD = 139
const LEA = 141
const RIP_RELATIVE = 5
const MODRM_RM_AND_MODE = 199
const REX_W = 72
const REX_WR = 76
const REX_WB = 73
const MOV_IMMEDIATE = 199
const REGISTER_DIRECT = 192

# AArch64 instruction words and the bits that identify them.
const NOP = 3573751839
const MOVZ_X0_LSL16 = 3533701120
const MOVK_X0 = 4068474880
const ADRP_MASK = 2667577344
const ADRP = 2415919104
const LDR_X_MASK = 4290772992
const LDR_X = 4181721088
const ADD_X_MASK = 4286578688
const ADD_X = 2432696320
const BLR_MASK = 4294966303
const BLR = 3594452992
const ADRP_X0_MASK = 2667577375
const ADD_X0_MASK = 4290774015
const ADD_X0 = 2432696320
const BL_MASK = 4227858432
const BL = 2483027968
const MRS_X0_TPIDR_EL0 = 3577466944
const ADD_X0_LSL12 = 2436890624

pure raw(values: List[Int]) -> Bytes {
  bytes.from_ints(values) ?? b""
}

pure at(data: Bytes, index: Int) -> Int {
  if index < 0 { return -1 }
  data.byte_at(index) ?? -1
}

pure has(data: Bytes, start: Int, expected: List[Int]) -> Bool {
  for position, value in expected {
    if at(data, start + position) != value { return false }
  }
  true
}

pure immediate(value: Int) -> Result[Bytes, Rejected] {
  match bytes.pack_signed(value, 4, "little") {
    Ok(field) => Ok(field)
    Err(_) => Err(Rejected.OutOfRange(message: f"offset {value} from the thread pointer does not fit in 32 bits"))
  }
}

pure reject(what: Str) -> Rejected {
  Rejected.Sequence(message: f"illegal instruction sequence for {what}")
}

## Whether the relocation is a load from the thread-pointer slot that cannot become an immediate move: the field stays a
## RIP-relative operand, and the slot holds the offset. Only an amd64 GOTTPOFF that is not a mov into a register is one.
export pure needs_slot(machine: request.Machine, data: Bytes, kind: Int, offset: Int) -> Bool {
  match machine {
    request.Amd64 => kind == AMD64_GOTTPOFF and immediate_move(data, offset - 3, MOV_LOAD) == null
    request.Arm64 => false
  }
}

## Whether the relocation starts a sequence that is rewritten, which the ordinary field arithmetic does not handle.
## data is the section's contents.
export pure rewrites(machine: request.Machine, data: Bytes, kind: Int, offset: Int) -> Bool {
  match machine {
    request.Amd64 => kind in [AMD64_TLSGD, AMD64_TLSLD, AMD64_GOTTPOFF, AMD64_GOTPC32_TLSDESC, AMD64_TLSDESC_CALL] and !needs_slot(machine, data, kind, offset)
    request.Arm64 => kind in [ARM64_TLSGD_ADR_PAGE21, ARM64_TLSDESC_ADR_PAGE21, ARM64_TLSDESC_LD64_LO12, ARM64_TLSDESC_ADD_LO12, ARM64_TLSDESC_CALL]
  }
}

## Whether the sequence a relocation starts is rewritten in place for an output of this kind: every kind but a
## dynamic output rewrites a sequence it recognizes, and a position-independent or dynamic executable with link-time
## relaxation rewrites its local-dynamic sequence.
export pure rewritten(machine: request.Machine, output_kind: request.OutputKind, relax: Bool, data: Bytes, kind: Int, offset: Int) -> Bool {
  if !rewrites(machine, data, kind, offset) { return false }
  let dynamic = output_kind is request.Pie or output_kind is request.Shared or output_kind is request.Exec
  if !dynamic { return true }
  machine == request.Amd64 and kind == AMD64_TLSLD and relax and (output_kind is request.Pie or output_kind is request.Exec)
}

# mov or lea of a RIP-relative operand into a register: REX, opcode, ModRM. The same register gets the immediate.
pure immediate_move(data: Bytes, start: Int, opcode: Int) -> List[Int]? {
  let modrm = at(data, start + 2)
  if at(data, start + 1) != opcode or modrm < 0 or modrm.word_and(MODRM_RM_AND_MODE) != RIP_RELATIVE { return null }
  let register = modrm.word_shr(3).word_and(7)
  let rex = at(data, start)
  if rex == REX_W { return [REX_W, MOV_IMMEDIATE, REGISTER_DIRECT + register] }
  if rex == REX_WR { return [REX_WB, MOV_IMMEDIATE, REGISTER_DIRECT + register] }
  null
}

# The offset field of the instruction before it: the symbol, plus whatever the addend adds to the instruction's end.
pure instruction_end_offset(symbol: Int, entry: object.Relocation, thread_pointer: Int) -> Int {
  symbol + entry.addend + 4 - thread_pointer
}

pure amd64_initial_exec(data: Bytes, entry: object.Relocation, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let start = entry.offset - 3
  let move = immediate_move(data, start, MOV_LOAD)
  guard let opcode = move else { return Err(reject("R_X86_64_GOTTPOFF")) }
  let field = immediate(instruction_end_offset(symbol, entry, frame.thread_pointer))?
  Ok(Patch(start: start, contents: bytes.concat([raw(opcode), field]), absorbed: 0))
}

pure amd64_descriptor(data: Bytes, entry: object.Relocation, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let start = entry.offset - 3
  let move = immediate_move(data, start, LEA)
  guard let opcode = move else { return Err(reject("R_X86_64_GOTPC32_TLSDESC")) }
  let field = immediate(instruction_end_offset(symbol, entry, frame.thread_pointer))?
  Ok(Patch(start: start, contents: bytes.concat([raw(opcode), field]), absorbed: 0))
}

# call *(%rax) becomes a two-byte nop: the value that the descriptor call returned is already in %rax.
pure amd64_descriptor_call(data: Bytes, entry: object.Relocation) -> Result[Patch, Rejected] {
  if !has(data, entry.offset, [255, 16]) { return Err(reject("R_X86_64_TLSDESC_CALL")) }
  Ok(Patch(start: entry.offset, contents: raw([102, 144]), absorbed: 0))
}

# The call that follows a general-dynamic or local-dynamic lea, as the relocation of its operand: direct, or through the
# global offset table. Its operand is at the lea's operand + gap.
pure call_reloc(entries: List[object.Relocation], index: Int, gap: Int) -> object.Relocation? {
  if index + 1 >= entries.len() { return null }
  let next = entries[index + 1]
  if next.offset != entries[index].offset + gap { return null }
  next
}

pure amd64_general_dynamic(data: Bytes, entries: List[object.Relocation], index: Int, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let entry = entries[index]
  let start = entry.offset - 4
  if let call = call_reloc(entries, index, 8) {
    let direct = call.kind == AMD64_PLT32 or call.kind == AMD64_PC32
    let through_table = call.kind == AMD64_GOTPCREL or call.kind == AMD64_GOTPCRELX
    let lea = has(data, start, [102, 72, 141, 61])
    let call_prefix = if direct { has(data, entry.offset + 4, [102, 102, 72, 232]) } else { through_table and has(data, entry.offset + 4, [102, 72, 255, 21]) }
    if lea and call_prefix {
      let field = immediate(instruction_end_offset(symbol, entry, frame.thread_pointer))?
      # mov %fs:0, %rax; add $offset, %rax
      return Ok(Patch(start: start, contents: bytes.concat([raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192]), field]), absorbed: 1))
    }
  }
  let large = call_reloc(entries, index, 6)
  let large_start = entry.offset - 3
  let large_pair = large != null and (large.kind == AMD64_PLTOFF64) and has(data, large_start, [72, 141, 61]) and has(data, entry.offset + 4, [72, 184])
  if large_pair {
    let field = immediate(instruction_end_offset(symbol, entry, frame.thread_pointer))?
    return Ok(Patch(start: large_start, contents: bytes.concat([raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 129, 192]), field, raw([102, 15, 31, 68, 0, 0])]), absorbed: 1))
  }
  Err(reject("R_X86_64_TLSGD"))
}

pure amd64_local_dynamic(data: Bytes, entries: List[object.Relocation], index: Int, frame: Frame) -> Result[Patch, Rejected] {
  let entry = entries[index]
  let start = entry.offset - 3
  if !has(data, start, [72, 141, 61]) { return Err(reject("R_X86_64_TLSLD")) }
  let size = immediate(frame.thread_pointer - frame.block_start)?
  # The block's start is the thread pointer less the block's size.
  let direct = call_reloc(entries, index, 5)
  if direct != null and (direct.kind == AMD64_PLT32 or direct.kind == AMD64_PC32) and has(data, entry.offset + 4, [232]) {
    # xor %eax, %eax; mov %fs:(%rax), %rax; sub $size, %rax
    return Ok(Patch(start: start, contents: bytes.concat([raw([49, 192, 100, 72, 139, 0, 72, 45]), size]), absorbed: 1))
  }
  let indirect = call_reloc(entries, index, 6)
  if indirect != null and (indirect.kind == AMD64_GOTPCREL or indirect.kind == AMD64_GOTPCRELX) and has(data, entry.offset + 4, [255, 21]) {
    # xor %rax, %rax; mov %fs:(%rax), %rax; sub $size, %rax
    return Ok(Patch(start: start, contents: bytes.concat([raw([72, 49, 192, 100, 72, 139, 0, 72, 45]), size]), absorbed: 1))
  }
  if indirect != null and indirect.kind == AMD64_PLTOFF64 and has(data, start, [72, 141, 61]) and has(data, entry.offset + 4, [72, 184]) {
    return Ok(Patch(start: start, contents: bytes.concat([raw([100, 72, 139, 4, 37, 0, 0, 0, 0, 72, 45]), size, raw([15, 31, 128, 0, 0, 0, 0])]), absorbed: 1))
  }
  Err(reject("R_X86_64_TLSLD"))
}

pure arm64_word(data: Bytes, entry: object.Relocation) -> Int {
  bytes.read_le(data, 4, entry.offset) ?? 0
}

pure arm64_instruction(word: Int) -> Bytes {
  bytes.pack_le(word, 4) ?? b""
}

# The descriptor call sequence becomes: nop, nop, movz x0, #offset>>16, lsl 16, movk x0, #offset&0xffff.
pure arm64_descriptor(data: Bytes, entry: object.Relocation, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let word = arm64_word(data, entry)
  let offset = symbol + entry.addend - frame.thread_pointer
  if offset < 0 or offset >= 4294967296 { return Err(Rejected.OutOfRange(message: f"offset {offset} from the thread pointer does not fit: outside the range [0, 4294967296)")) }
  let name = "R_AARCH64_TLSDESC"
  if entry.kind == ARM64_TLSDESC_ADR_PAGE21 {
    if word.word_and(ADRP_MASK) != ADRP { return Err(reject(name)) }
    return Ok(Patch(start: entry.offset, contents: arm64_instruction(NOP), absorbed: 0))
  }
  if entry.kind == ARM64_TLSDESC_LD64_LO12 {
    if word.word_and(LDR_X_MASK) != LDR_X { return Err(reject(name)) }
    return Ok(Patch(start: entry.offset, contents: arm64_instruction(NOP), absorbed: 0))
  }
  if entry.kind == ARM64_TLSDESC_ADD_LO12 {
    if word.word_and(ADD_X_MASK) != ADD_X { return Err(reject(name)) }
    return Ok(Patch(start: entry.offset, contents: arm64_instruction(MOVZ_X0_LSL16.word_or(offset.word_shr(16).word_and(65535).word_shl(5))), absorbed: 0))
  }
  if word.word_and(BLR_MASK) != BLR { return Err(reject(name)) }
  Ok(Patch(start: entry.offset, contents: arm64_instruction(MOVK_X0.word_or(offset.word_and(65535).word_shl(5))), absorbed: 0))
}

pure arm64_word_at(data: Bytes, offset: Int) -> Int {
  if offset < 0 or offset + 4 > data.len() { return -1 }
  bytes.read_le(data, 4, offset) ?? -1
}

# adrp x0, foo; add x0, x0, :tlsgd_lo12:foo; bl __tls_get_addr become: mrs x0, tpidr_el0; add x0, x0, #hi12, lsl 12;
# add x0, x0, #lo12. The donor keeps a pair of slots for __tls_get_addr; here it needs neither.
pure arm64_general_dynamic(data: Bytes, entries: List[object.Relocation], index: Int, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let entry = entries[index]
  let name = "R_AARCH64_TLSGD"
  if index + 2 >= entries.len() { return Err(reject(name)) }
  let add = entries[index + 1]
  let call = entries[index + 2]
  if add.kind != ARM64_TLSGD_ADD_LO12_NC or add.offset != entry.offset + 4 or call.kind != ARM64_CALL26 or call.offset != entry.offset + 8 { return Err(reject(name)) }
  if arm64_word_at(data, entry.offset).word_and(ADRP_X0_MASK) != ADRP or arm64_word_at(data, add.offset).word_and(ADD_X0_MASK) != ADD_X0 { return Err(reject(name)) }
  if arm64_word_at(data, call.offset).word_and(BL_MASK) != BL { return Err(reject(name)) }
  let offset = symbol + entry.addend - frame.thread_pointer
  if offset < 0 or offset >= 16777216 { return Err(Rejected.OutOfRange(message: f"offset {offset} from the thread pointer does not fit: outside the range [0, 16777216)")) }
  let words = [MRS_X0_TPIDR_EL0, ADD_X0_LSL12.word_or(offset.word_shr(12).word_and(4095).word_shl(10)), ADD_X0.word_or(offset.word_and(4095).word_shl(10))]
  Ok(Patch(start: entry.offset, contents: bytes.concat([arm64_instruction(word) for word in words]), absorbed: 2))
}

## The rewrite for entries[index], a relocation that rewrites accepts. symbol is the symbol's address.
## entries are sorted by offset. data is the section's contents before any rewrite.
export pure rewrite(machine: request.Machine, data: Bytes, entries: List[object.Relocation], index: Int, symbol: Int, frame: Frame) -> Result[Patch, Rejected] {
  let entry = entries[index]
  match machine {
    request.Amd64 => {
      if entry.kind == AMD64_GOTTPOFF { return amd64_initial_exec(data, entry, symbol, frame) }
      if entry.kind == AMD64_GOTPC32_TLSDESC { return amd64_descriptor(data, entry, symbol, frame) }
      if entry.kind == AMD64_TLSDESC_CALL { return amd64_descriptor_call(data, entry) }
      if entry.kind == AMD64_TLSGD { return amd64_general_dynamic(data, entries, index, symbol, frame) }
      amd64_local_dynamic(data, entries, index, frame)
    }
    request.Arm64 => {
      if entry.kind == ARM64_TLSGD_ADR_PAGE21 { return arm64_general_dynamic(data, entries, index, symbol, frame) }
      arm64_descriptor(data, entry, symbol, frame)
    }
  }
}

## The relocation types that describe the instructions written for the sequence entries[index] starts and the
## relocations it absorbs. Empty means the original types stay, as the donor leaves amd64 TLS sequences.
export pure emitted_kinds(machine: request.Machine, kind: Int, absorbed: Int) -> List[Int] {
  match machine {
    request.Amd64 => []
    request.Arm64 => {
      if kind == ARM64_TLSDESC_ADR_PAGE21 { return [ARM64_NONE] }
      if kind == ARM64_TLSDESC_LD64_LO12 { return [ARM64_NONE] }
      if kind == ARM64_TLSDESC_ADD_LO12 { return [ARM64_TLSLE_MOVW_TPREL_G1] }
      if kind == ARM64_TLSDESC_CALL { return [ARM64_TLSLE_MOVW_TPREL_G0_NC] }
      if kind == ARM64_TLSGD_ADR_PAGE21 and absorbed == 2 { return [ARM64_NONE, ARM64_TLSLE_ADD_TPREL_HI12, ARM64_TLSLE_ADD_TPREL_LO12_NC] }
      []
    }
  }
}

## Whether the rewrite depends on the relocation's symbol. A local-dynamic lea and a descriptor call on amd64 do not.
export pure uses_symbol(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind != AMD64_TLSLD and kind != AMD64_TLSDESC_CALL
    request.Arm64 => true
  }
}
