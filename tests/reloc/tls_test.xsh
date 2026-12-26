use src.contracts.object
use src.contracts.relocation
use src.contracts.request
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.tls

const PC32 = 2
const PLT32 = 4
const GOTPCREL = 9
const TLSGD = 19
const TLSLD = 20
const GOTTPOFF = 22
const GOTPC32_TLSDESC = 34
const TLSDESC_CALL = 35
const GOTPCRELX = 41

# The thread pointer is 0x1000 and the block starts 0x10 bytes before it.
pure frame() -> tls.Frame {
  tls.Frame(thread_pointer: 4096, block_start: 4080)
}

pure reloc(offset: Int, kind: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: 1, addend: -4)
}

pure raw(values: List[Int]) -> Bytes {
  bytes.from_ints(values) ?? b""
}

pure patched(machine: request.Machine, data: Bytes, entries: List[object.Relocation], index: Int, symbol: Int) -> Str {
  match tls.rewrite(machine, data, entries, index, symbol, frame()) {
    Ok(patch) => f"{patch.start} {patch.contents.hex()} {patch.absorbed}"
    Err(problem) => problem.message
  }
}

test initial_exec_load_becomes_an_immediate_move_into_the_same_register {
  # mov foo@gottpoff(%rip), %rax becomes mov $-8, %rax, for foo at 8 bytes below the thread pointer.
  assert patched(request.Amd64, raw([72, 139, 5, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 4088) == "0 48c7c0f8ffffff 0"
  assert patched(request.Amd64, raw([72, 139, 13, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 4088) == "0 48c7c1f8ffffff 0"
  # An extended register moves from REX.R to REX.B.
  assert patched(request.Amd64, raw([76, 139, 13, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 4088) == "0 49c7c1f8ffffff 0"
  assert patched(request.Amd64, raw([144, 144, 72, 139, 5, 0, 0, 0, 0]), [reloc(5, GOTTPOFF)], 0, 4088) == "2 48c7c0f8ffffff 0"
}

test initial_exec_refuses_what_is_not_a_load_from_the_table {
  let refused = "illegal instruction sequence for R_X86_64_GOTTPOFF"
  assert patched(request.Amd64, raw([72, 141, 5, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 4088) == refused
  assert patched(request.Amd64, raw([72, 139, 69, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 4088) == refused
  assert patched(request.Amd64, raw([139, 5, 0, 0, 0, 0]), [reloc(2, GOTTPOFF)], 0, 4088) == refused
  assert patched(request.Amd64, raw([5, 0, 0, 0, 0]), [reloc(1, GOTTPOFF)], 0, 4088) == refused
}

test an_offset_that_does_not_fit_the_immediate_is_refused_as_out_of_range {
  match tls.rewrite(request.Amd64, raw([72, 139, 5, 0, 0, 0, 0]), [reloc(3, GOTTPOFF)], 0, 8589934592, frame()) {
    Ok(_) => assert false, "accepted an offset beyond 32 bits"
    Err(tls.Rejected.OutOfRange {..}) => ()
    Err(_) => assert false, "refused for the wrong reason"
  }
}

test general_dynamic_call_becomes_a_read_of_the_thread_pointer_and_an_add {
  # lea foo@tlsgd(%rip), %rdi; call __tls_get_addr. The rewrite covers the call and absorbs its relocation.
  let direct = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0])
  assert patched(request.Amd64, direct, [reloc(4, TLSGD), reloc(12, PLT32)], 0, 4088) == "0 64488b0425000000004881c0f8ffffff 1"
  let through_table = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 72, 255, 21, 0, 0, 0, 0])
  assert patched(request.Amd64, through_table, [reloc(4, TLSGD), reloc(12, GOTPCRELX)], 0, 4088) == "0 64488b0425000000004881c0f8ffffff 1"
}

test large_model_general_dynamic_and_local_dynamic_sequences_take_22_bytes {
  let gd = raw([72, 141, 61, 0, 0, 0, 0, 72, 184, 0, 0, 0, 0, 0, 0, 0, 0, 72, 1, 216, 255, 208])
  assert patched(request.Amd64, gd, [reloc(3, TLSGD), reloc(9, 31)], 0, 4088) == "0 64488b0425000000004881c0f8ffffff660f1f440000 1"
  assert patched(request.Amd64, gd, [reloc(3, TLSLD), reloc(9, 31)], 0, 0) == "0 64488b042500000000482d100000000f1f8000000000 1"
  assert patched(request.Amd64, gd, [reloc(3, TLSGD)], 0, 4088) == "illegal instruction sequence for R_X86_64_TLSGD"
}

test general_dynamic_without_its_call_is_refused {
  let direct = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0])
  let refused = "illegal instruction sequence for R_X86_64_TLSGD"
  assert patched(request.Amd64, direct, [reloc(4, TLSGD)], 0, 4088) == refused
  assert patched(request.Amd64, direct, [reloc(4, TLSGD), reloc(13, PLT32)], 0, 4088) == refused
  assert patched(request.Amd64, direct, [reloc(4, TLSGD), reloc(12, GOTPCREL)], 0, 4088) == refused
  assert patched(request.Amd64, raw([102, 72, 141, 61, 0, 0, 0, 0, 144, 144, 72, 232, 0, 0, 0, 0]), [reloc(4, TLSGD), reloc(12, PLT32)], 0, 4088) == refused
  assert patched(request.Amd64, raw([144, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0]), [reloc(4, TLSGD), reloc(12, PLT32)], 0, 4088) == refused
}

test local_dynamic_call_becomes_the_start_of_the_block {
  # The block's start is the thread pointer less the block's size, here 16.
  let direct = raw([72, 141, 61, 0, 0, 0, 0, 232, 0, 0, 0, 0])
  assert patched(request.Amd64, direct, [reloc(3, TLSLD), reloc(8, PLT32)], 0, 0) == "0 31c064488b00482d10000000 1"
  assert patched(request.Amd64, direct, [reloc(3, TLSLD), reloc(8, PC32)], 0, 0) == "0 31c064488b00482d10000000 1"
  let through_table = raw([72, 141, 61, 0, 0, 0, 0, 255, 21, 0, 0, 0, 0])
  assert patched(request.Amd64, through_table, [reloc(3, TLSLD), reloc(9, GOTPCRELX)], 0, 0) == "0 4831c064488b00482d10000000 1"
  assert patched(request.Amd64, direct, [reloc(3, TLSLD)], 0, 0) == "illegal instruction sequence for R_X86_64_TLSLD"
  assert patched(request.Amd64, through_table, [reloc(3, TLSLD), reloc(8, GOTPCRELX)], 0, 0) == "illegal instruction sequence for R_X86_64_TLSLD"
}

test descriptor_sequence_becomes_an_immediate_move_and_a_nop {
  # lea foo@tlsdesc(%rip), %rax; call *(%rax)
  let lea = raw([72, 141, 5, 0, 0, 0, 0, 255, 16])
  assert patched(request.Amd64, lea, [reloc(3, GOTPC32_TLSDESC), reloc(7, TLSDESC_CALL)], 0, 4088) == "0 48c7c0f8ffffff 0"
  assert patched(request.Amd64, lea, [reloc(3, GOTPC32_TLSDESC), reloc(7, TLSDESC_CALL)], 1, 4088) == "7 6690 0"
  assert patched(request.Amd64, raw([72, 139, 5, 0, 0, 0, 0, 255, 16]), [reloc(3, GOTPC32_TLSDESC)], 0, 4088) == "illegal instruction sequence for R_X86_64_GOTPC32_TLSDESC"
  assert patched(request.Amd64, raw([255, 17]), [reloc(0, TLSDESC_CALL)], 0, 4088) == "illegal instruction sequence for R_X86_64_TLSDESC_CALL"
}

test only_the_sequences_that_are_rewritten_are_claimed_and_two_need_no_symbol {
  let load = raw([72, 139, 5, 0, 0, 0, 0])
  let sum = raw([72, 3, 5, 0, 0, 0, 0])
  assert tls.rewrites(request.Amd64, load, reloc(3, TLSGD))
  assert tls.rewrites(request.Amd64, load, reloc(3, GOTTPOFF))
  assert !tls.rewrites(request.Amd64, load, reloc(3, 23))
  assert !tls.rewrites(request.Amd64, load, reloc(3, PC32))
  # add foo@gottpoff(%rip), %rax keeps reading the slot.
  assert !tls.rewrites(request.Amd64, sum, reloc(3, GOTTPOFF))
  assert tls.needs_slot(request.Amd64, sum, reloc(3, GOTTPOFF))
  assert !tls.needs_slot(request.Amd64, load, reloc(3, GOTTPOFF))
  assert !tls.uses_symbol(request.Amd64, TLSLD)
  assert !tls.uses_symbol(request.Amd64, TLSDESC_CALL)
  assert tls.uses_symbol(request.Amd64, GOTTPOFF)
  assert tls.rewrites(request.Arm64, load, reloc(0, 562))
  assert !tls.rewrites(request.Arm64, load, reloc(0, 549))
}

pure arm_reloc(offset: Int, kind: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: 1, addend: 0)
}

test descriptor_sequence_on_arm64_becomes_two_nops_a_move_and_a_keep {
  # The offset from the thread pointer is 0x12345.
  let symbol = 4096 + 74565
  let adrp = raw([0, 0, 0, 144])
  let load = raw([1, 0, 64, 249])
  let add = raw([0, 0, 0, 145])
  let call = raw([32, 0, 63, 214])
  assert patched(request.Arm64, adrp, [arm_reloc(0, 562)], 0, symbol) == "0 1f2003d5 0"
  assert patched(request.Arm64, load, [arm_reloc(0, 563)], 0, symbol) == "0 1f2003d5 0"
  assert patched(request.Arm64, add, [arm_reloc(0, 564)], 0, symbol) == "0 2000a0d2 0"
  assert patched(request.Arm64, call, [arm_reloc(0, 569)], 0, symbol) == "0 a06884f2 0"
}

test descriptor_sequence_on_arm64_checks_each_instruction_and_the_offset {
  let refused = "illegal instruction sequence for R_AARCH64_TLSDESC"
  assert patched(request.Arm64, raw([0, 0, 0, 145]), [arm_reloc(0, 562)], 0, 4096) == refused
  assert patched(request.Arm64, raw([0, 0, 0, 144]), [arm_reloc(0, 564)], 0, 4096) == refused
  assert patched(request.Arm64, raw([0, 0, 0, 145]), [arm_reloc(0, 563)], 0, 4096) == refused
  assert patched(request.Arm64, raw([0, 0, 0, 144]), [arm_reloc(0, 569)], 0, 4096) == refused
  # A thread-local variable below the thread pointer is not in a variant 1 block.
  match tls.rewrite(request.Arm64, raw([0, 0, 0, 145]), [arm_reloc(0, 564)], 0, 4095, frame()) {
    Ok(_) => assert false, "accepted a negative offset"
    Err(tls.Rejected.OutOfRange {..}) => ()
    Err(_) => assert false, "refused for the wrong reason"
  }
}

pure amd64_field(kind: Int, size: Int, symbol: Int, addend: Int) -> Str {
  match amd64.encode(kind, bytes.zero(size) ?? b"", relocation.Operands(symbol: symbol, addend: addend, place: 0)) {
    Ok(field) => field.hex()
    Err(problem) => problem.message
  }
}

test local_exec_and_dtp_relative_fields_on_amd64 {
  # S is already the distance from the thread pointer or from the block's start.
  assert amd64_field(23, 4, -8, 0) == "f8ffffff"
  assert amd64_field(23, 4, -16, 4) == "f4ffffff"
  assert amd64_field(18, 8, -8, 0) == "f8ffffffffffffff"
  assert amd64_field(21, 4, 16, 4) == "14000000"
  assert amd64_field(17, 8, 16, 0) == "1000000000000000"
  assert amd64_field(23, 4, 4294967296, 0) == "4294967296 does not fit: outside the signed range -2147483648..2147483647"
  assert amd64.width(23) == 4
  assert amd64.width(18) == 8
  assert amd64.width(21) == 4
  assert amd64.width(17) == 8
}

test processors_say_what_s_stands_for_in_thread_local_relocations {
  assert amd64.reference(23) is relocation.TpOffset
  assert amd64.reference(18) is relocation.TpOffset
  assert amd64.reference(21) is relocation.DtpOffset
  assert amd64.reference(17) is relocation.DtpOffset
  assert amd64.reference(22) is relocation.TpSlot
  assert arm64.reference(549) is relocation.TpOffset
  assert arm64.reference(551) is relocation.TpOffset
  assert arm64.reference(545) is relocation.TpOffset
  assert arm64.reference(1030) is relocation.TpOffset
  assert arm64.reference(1029) is relocation.DtpOffset
  assert arm64.reference(541) is relocation.TpSlot
  assert arm64.reference(542) is relocation.TpSlot
  assert arm64.reference(562) is relocation.Descriptor
}

pure arm_field(kind: Int, before: List[Int], symbol: Int, addend: Int, place: Int) -> Str {
  match arm64.encode(kind, raw(before), relocation.Operands(symbol: symbol, addend: addend, place: place)) {
    Ok(field) => field.hex()
    Err(problem) => problem.message
  }
}

test local_exec_forms_on_arm64 {
  let add = [0, 0, 0, 145]
  let movz = [0, 0, 128, 210]
  # add x0, x0, #0x123, lsl 12 and add x0, x0, #0x456 for the offset 0x123456.
  assert arm_field(549, add, 1193046, 0, 0) == "008c0491"
  assert arm_field(551, add, 1193046, 0, 0) == "00581191"
  assert arm_field(550, add, 1193046, 0, 0) == "1193046 does not fit: outside the range [0, 4096)"
  assert arm_field(550, add, 1110, 0, 0) == arm_field(551, add, 1110, 0, 0)
  assert arm_field(549, add, 16777216, 0, 0) == "16777216 does not fit: outside the range [0, 16777216)"
  assert arm_field(549, add, -16, 0, 0) == "-16 does not fit: outside the range [0, 16777216)"
  assert arm_field(548, movz, 74565, 0, 0) == "a06884d2"
  assert arm_field(545, movz, 74565, 0, 0) == "200080d2"
  # A negative offset turns the move into MOVN of the complement.
  assert arm_field(547, movz, -2, 0, 0) == "20008092"
  assert arm_field(547, movz, 32768, 0, 0) == "32768 does not fit: outside the range [-32768, 32768)"
  # ldr x0, [x0, #0x458] takes the offset in units of 8.
  assert arm_field(559, [0, 0, 64, 249], 1112, 0, 0) == "002c42f9"
  assert arm_field(1030, [0, 0, 0, 0, 0, 0, 0, 0], 16, 8, 0) == "1800000000000000"
}

test initial_exec_forms_on_arm64_encode_like_the_forms_through_the_table {
  assert arm_field(541, [0, 0, 0, 144], 268771328, 0, 268435456) == arm_field(311, [0, 0, 0, 144], 268771328, 0, 268435456)
  assert arm_field(542, [0, 0, 64, 249], 268771336, 0, 0) == arm_field(312, [0, 0, 64, 249], 268771336, 0, 0)
  assert arm_field(542, [0, 0, 64, 249], 268771332, 0, 0) == arm_field(312, [0, 0, 64, 249], 268771332, 0, 0)
}
