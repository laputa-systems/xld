use src.contracts.relocation
use src.reloc.arm64

const PLACE = 268435456
const MOVZ_X1 = [1, 0, 128, 210]
const MOVN_X1 = [1, 0, 128, 146]
const MOVZ_X1_HW1 = [1, 0, 160, 210]
const LDR_X1 = [33, 0, 64, 249]
const LDR_X1_LARGE_OFFSET = [33, 252, 127, 249]
const BRANCH = [0, 0, 0, 20]

# The field after relocation as hex, or the kind of failure.
pure patched(kind: Int, before: List[Int], symbol: Int, addend: Int) -> Str {
  let field = bytes.from_ints(before) ?? bytes.from_ints([])?
  match arm64.encode(kind, field, relocation.Operands(symbol: symbol, addend: addend, place: PLACE)) {
    Ok(result) => result.hex()
    Err(relocation.EncodeError.OutOfRange {..}) => "out-of-range"
    Err(_) => "misaligned"
  }
}

pure message(kind: Int, before: List[Int], symbol: Int) -> Str {
  let field = bytes.from_ints(before) ?? bytes.from_ints([])?
  match arm64.encode(kind, field, relocation.Operands(symbol: symbol, addend: 0, place: PLACE)) {
    Ok(result) => result.hex()
    Err(error) => error.message
  }
}

test widths_follow_the_field {
  assert arm64.width(259) == 2
  assert arm64.width(262) == 2
  assert arm64.width(260) == 8
  assert arm64.width(258) == 4
  assert arm64.width(263) == 4
  assert arm64.width(299) == 4
  assert arm64.width(293) == 4
  assert arm64.width(256) == null
}

test load_store_offsets_must_match_the_access_size {
  assert patched(278, LDR_X1, 3, 0) == "210c40f9"
  assert patched(284, LDR_X1, 6, 0) == "210c40f9"
  assert patched(284, LDR_X1, 1, 0) == "misaligned"
  assert patched(285, LDR_X1, 8, 0) == "210840f9"
  assert patched(285, LDR_X1, 2, 0) == "misaligned"
  assert patched(286, LDR_X1, 8, 0) == "210440f9"
  assert patched(286, LDR_X1, 4, 0) == "misaligned"
  assert patched(286, LDR_X1, 4, 4) == "210440f9"
  assert patched(299, LDR_X1, 4112, 0) == "210440f9"
  assert patched(299, LDR_X1, 8, 0) == "misaligned"
}

test the_old_immediate_is_replaced {
  assert patched(286, LDR_X1_LARGE_OFFSET, 8, 0) == "210440f9"
  assert patched(277, [0, 252, 63, 145], 16, 0) == "00400091"
}

test misaligned_branches_are_refused {
  assert patched(279, BRANCH, PLACE + 2, 0) == "misaligned"
  assert patched(280, BRANCH, PLACE + 1, 0) == "misaligned"
  assert patched(273, BRANCH, PLACE + 6, 0) == "misaligned"
  assert patched(283, BRANCH, PLACE + 2, 0) == "misaligned"
}

test branch_ranges_end_one_instruction_short {
  assert patched(279, [1, 0, 0, 54], PLACE + 32764, 0) == "e1ff0336"
  assert patched(279, [1, 0, 0, 54], PLACE + 32768, 0) == "out-of-range"
  assert patched(279, [1, 0, 0, 54], PLACE - 32768, 0) == "01000436"
  assert patched(279, [1, 0, 0, 54], PLACE - 32772, 0) == "out-of-range"
  assert patched(280, [1, 0, 0, 84], PLACE + 1048572, 0) == "e1ff7f54"
  assert patched(280, [1, 0, 0, 84], PLACE + 1048576, 0) == "out-of-range"
  assert patched(280, [1, 0, 0, 84], PLACE - 1048576, 0) == "01008054"
  assert patched(280, [1, 0, 0, 84], PLACE - 1048580, 0) == "out-of-range"
}

test out_of_range_message_names_the_value_and_the_range {
  assert message(279, [1, 0, 0, 54], PLACE + 32768) == "32768 does not fit: outside the range [-32768, 32768)"
  assert message(259, [0, 0], 65536) == "65536 does not fit: outside the range [-32768, 65536)"
}

test an_unresolved_weak_branch_becomes_a_nop {
  let field = bytes.from_ints(BRANCH) ?? b""
  let far = PLACE + 4294967296
  match arm64.encode(283, field, relocation.Operands(symbol: 0, addend: 0, place: far, weak_undefined: true)) {
    Ok(result) => assert result.hex() == "1f2003d5", result.hex()
    Err(_) => assert false, "weak call"
  }
  match arm64.encode(282, field, relocation.Operands(symbol: 0, addend: 0, place: far, weak_undefined: true)) {
    Ok(result) => assert result.hex() == "1f2003d5", result.hex()
    Err(_) => assert false, "weak jump"
  }
  match arm64.encode(283, field, relocation.Operands(symbol: 0, addend: 0, place: far)) {
    Ok(_) => assert false, "far call"
    Err(_) => ()
  }
}

pure u32bytes(values: List[Int]) -> Bytes {
  bytes.from_ints(values) ?? bytes.from_ints([])?
}

test got_load_pair_relaxes_to_adrp_and_add_into_one_register {
  let adrp = u32bytes([8, 0, 0, 144])
  let ldr = u32bytes([8, 1, 64, 249])
  match arm64.relax_got_pair(adrp, ldr, PLACE + 4096 + 564, PLACE) {
    Ok(patched) => assert (patched ?? b"").hex() == "080000b008d10891"
    Err(_) => assert false, "relaxed"
  }
  match arm64.relax_got_pair(u32bytes([8, 0, 0, 144]), u32bytes([9, 1, 64, 249]), PLACE, PLACE) {
    Ok(patched) => assert patched == null
    Err(_) => assert false, "rejected"
  }
  match arm64.relax_got_pair(ldr, ldr, PLACE, PLACE) {
    Ok(patched) => assert patched == null
    Err(_) => assert false, "rejected"
  }
}

test adrp_add_pair_relaxes_to_nop_and_adr {
  let adrp = u32bytes([8, 0, 0, 144])
  let add = u32bytes([8, 1, 0, 145])
  match arm64.relax_address_pair(adrp, add, PLACE + 4096 + 564, PLACE) {
    Ok(patched) => assert (patched ?? b"").hex() == "1f2003d588910010"
    Err(_) => assert false, "relaxed"
  }
  match arm64.relax_address_pair(adrp, add, PLACE + 1048580, PLACE) {
    Ok(patched) => assert patched == null
    Err(_) => assert false, "rejected"
  }
  match arm64.relax_address_pair(adrp, u32bytes([9, 1, 0, 145]), PLACE, PLACE) {
    Ok(patched) => assert patched == null
    Err(_) => assert false, "rejected"
  }
  match arm64.relax_address_pair(add, add, PLACE, PLACE) {
    Ok(patched) => assert patched == null
    Err(_) => assert false, "rejected"
  }
}

test absolute_moves_check_only_without_nc {
  assert patched(263, MOVZ_X1, 65535, 0) == "e1ff9fd2"
  assert patched(263, MOVZ_X1, 65536, 0) == "out-of-range"
  assert patched(263, MOVZ_X1, -1, 0) == "out-of-range"
  assert patched(264, MOVZ_X1, 65536, 0) == "010080d2"
  assert patched(265, MOVZ_X1_HW1, 4294967295, 0) == "e1ffbfd2"
  assert patched(265, MOVZ_X1_HW1, 4294967296, 0) == "out-of-range"
  assert patched(266, MOVZ_X1_HW1, 4294967296, 0) == "0100a0d2"
  assert patched(269, [1, 0, 224, 210], 1311768467463790320, 0) == "8146e2d2"
}

test signed_absolute_moves_pick_movn_or_movz {
  assert patched(270, MOVZ_X1, -1, 0) == "01008092"
  assert patched(270, MOVZ_X1, -2, 0) == "21008092"
  assert patched(270, MOVN_X1, 5, 0) == "a10080d2"
  assert patched(270, MOVZ_X1, -65536, 0) == "e1ff9f92"
  assert patched(270, MOVZ_X1, -65537, 0) == "out-of-range"
  assert patched(270, MOVZ_X1, 65536, 0) == "out-of-range"
  assert patched(271, MOVZ_X1_HW1, -65537, 0) == "2100a092"
  assert patched(271, MOVZ_X1_HW1, 131072, 0) == "4100a0d2"
}

test relative_moves_follow_the_distance {
  assert patched(287, MOVZ_X1, PLACE - 4, 0) == "61008092"
  assert patched(287, MOVN_X1, PLACE + 4, 0) == "810080d2"
  assert patched(287, MOVZ_X1, PLACE + 32768, 0) == "out-of-range"
  assert patched(288, MOVZ_X1, PLACE + 65540, 0) == "810080d2"
  assert patched(289, MOVZ_X1_HW1, PLACE + 65536, 0) == "2100a0d2"
  assert patched(289, MOVZ_X1_HW1, PLACE - 65536, 0) == "0100a092"
  assert patched(289, MOVZ_X1_HW1, PLACE + 2147483648, 0) == "out-of-range"
}

test data_fields_write_the_low_bytes {
  assert patched(258, [0, 0, 0, 0], -2147483648, 0) == "00000080"
  assert patched(258, [0, 0, 0, 0], 4294967295, 0) == "ffffffff"
  assert patched(258, [0, 0, 0, 0], 4294967296, 0) == "out-of-range"
  assert patched(261, [0, 0, 0, 0], PLACE - 1, 0) == "ffffffff"
  assert patched(261, [0, 0, 0, 0], PLACE + 4294967296, 0) == "out-of-range"
  assert patched(260, [0, 0, 0, 0, 0, 0, 0, 0], PLACE - 8, 0) == "f8ffffffffffffff"
  assert patched(262, [0, 0], PLACE - 32769, 0) == "out-of-range"
}

test relative_vtable_relocations_use_four_byte_fields {
  assert arm64.width(314) == 4
  assert arm64.width(315) == 4
  assert arm64.reference(315) is relocation.Slot
  assert patched(314, [0, 0, 0, 0], PLACE + 100, 0) == "64000000"
  assert patched(315, [0, 0, 0, 0], PLACE + 8, -4) == "04000000"
}


test every_thread_local_kind_references_the_thread_pointer {
  # Every kind in THREAD_OFFSETS takes the thread-pointer offset, including the 128-bit local-exec load after the
  # TLSDESC range; a range fast path must not fall through to Address.
  for kind in [544, 545, 546, 547, 548, 549, 550, 551, 553, 555, 557, 559, 571, 1030] {
    assert arm64.reference(kind) is relocation.TpOffset, f"{kind}"
  }
  for kind in [541, 542] {
    assert arm64.reference(kind) is relocation.TpSlot, f"{kind}"
  }
  assert arm64.reference(1029) is relocation.DtpOffset
  for kind in [309, 311, 312, 315] {
    assert arm64.reference(kind) is relocation.Slot, f"{kind}"
  }
  for kind in [562, 563, 564] {
    assert arm64.reference(kind) is relocation.Descriptor, f"{kind}"
  }
  for kind in [257, 275, 277, 282, 283, 314] {
    assert arm64.reference(kind) is relocation.Address, f"{kind}"
  }
}
