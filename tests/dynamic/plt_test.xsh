use src.contracts.failure
use src.contracts.request
use src.dynamic.plt

# Expected bytes and addresses come from the donor's output: two small executables linked against a shared library
# in the lab, one with calls to f1 and f2 (and f3 taken by address, so canonical), one with f3 through the GOT.
const X86_PLT = 2102176
const X86_PLT_B_GOTPLT = 2110888
const X86_PLT_A_GOTPLT = 2110808
const X86_PAD = "cccccccccccccccccccccccccccc"
const ARM_PLT = 2163616
const ARM_B_GOTPLT = 2295216
const ARM_A_GOTPLT = 2295128

pure show(result: Result[Bytes, failure.LinkError]) -> Str {
  match result {
    Ok(data) => data.hex()
    Err(failure.LinkError.Overflow {..}) => "overflow"
    Err(failure.LinkError.Unsupported {..}) => "unsupported"
    Err(failure.LinkError.Malformed {..}) => "malformed"
    Err(_) => "other error"
  }
}

pure word_at(data: Bytes, at: Int) -> Int { bytes.unpack_le(data, width: 4, offset: at) ?? -1 }

# The page distance an ADRP at word 0 encodes, as a signed number.
pure adrp_pages(word: Int) -> Int {
  let field = word.word_shr(5).word_and(524287) * 4 + word.word_shr(29).word_and(3)
  if field >= 1048576 { field - 2097152 } else { field }
}

test sizes {
  assert plt.HEADER_SIZE == 32
  assert plt.ENTRY_SIZE == 16
  assert plt.GOT_ENTRY_SIZE == 16
  assert plt.GOT_PLT_HEADER_SIZE == 24
  assert plt.entry_offset(2) == 64
  assert plt.slot_offset(2) == 40
}

test amd64_header_matches_donor {
  let want = "f30f1efa4153ff3504220000ff2506220000" + X86_PAD
  assert show(plt.header(.Amd64, X86_PLT, X86_PLT_B_GOTPLT)) == want
  let other = "f30f1efa4153ff35b4210000ff25b6210000" + X86_PAD
  assert show(plt.header(.Amd64, X86_PLT, X86_PLT_A_GOTPLT)) == other
}

test amd64_entries_match_donor {
  assert show(plt.entry(.Amd64, 2102208, 2110912, 0, false)) == "41bb00000000ff25f4210000cccccccc"
  assert show(plt.entry(.Amd64, 2102224, 2110920, 1, false)) == "41bb01000000ff25ec210000cccccccc"
}

test amd64_canonical_entry_matches_donor {
  assert show(plt.entry(.Amd64, 2102240, 2110848, 2, true)) == "f30f1efa41bb02000000ff2590210000"
}

test amd64_got_entry_matches_donor {
  assert show(plt.got_entry(.Amd64, 2102240, 2106784, false)) == "ff25ba110000" + "cccccccccccccccccccc"
}

test amd64_ifunc_got_entry_has_endbr {
  let data = plt.got_entry(.Amd64, 2102240, 2106784, true)?
  assert data.len() == 16
  assert data.hex() == "f30f1efaff25b6110000" + "cccccccccccc"
}

test arm64_header_matches_donor {
  assert show(plt.header(.Arm64, ARM_PLT, ARM_B_GOTPLT)) == "5f2403d5f07bbfa91001009011e242f91002179120021fd6007d20d4007d20d4"
  assert show(plt.header(.Arm64, ARM_PLT, ARM_A_GOTPLT)) == "5f2403d5f07bbfa91001009011b642f910a2159120021fd6007d20d4007d20d4"
}

test arm64_entries_match_donor {
  assert show(plt.entry(.Arm64, 2163648, 2295240, 0, false)) == "1001009011e642f91022179120021fd6"
  assert show(plt.entry(.Arm64, 2163664, 2295248, 1, false)) == "1001009011ea42f91042179120021fd6"
  assert show(plt.entry(.Arm64, 2163680, 2295168, 2, false)) == "1001009011c242f91002169120021fd6"
}

test arm64_got_entry_matches_donor {
  assert show(plt.got_entry(.Arm64, 2163680, 2229672, false)) == "9000009011d642f920021fd6007d20d4"
}

test got_plt_holds_dynamic_then_header_address {
  let data = plt.got_plt(2106424, X86_PLT, 2)?
  assert data.hex() == "3824200000000000" + "0000000000000000" + "0000000000000000" + "a013200000000000" + "a013200000000000"
  assert plt.got_plt(2106424, X86_PLT, 0)?.len() == 24
  assert plt.got_plt(0, X86_PLT, 1)?.hex() == "0000000000000000" + "0000000000000000" + "0000000000000000" + "a013200000000000"
}

test every_entry_has_its_size {
  let machines: List[request.Machine] = [.Amd64, .Arm64]
  for machine in machines {
    assert plt.header(machine, 4096, 8192)?.len() == plt.HEADER_SIZE
    assert plt.entry(machine, 4096, 8192, 0, false)?.len() == plt.ENTRY_SIZE
    assert plt.got_entry(machine, 4096, 8192, false)?.len() == plt.GOT_ENTRY_SIZE
  }
}

test amd64_displacement_limits {
  # The entry's jump ends at plt+12 (plt+16 with endbr64); the signed 32-bit range holds exactly 2147483647 forward.
  assert show(plt.entry(.Amd64, 1000, 1000 + 12 + 2147483647, 0, false)) != "overflow"
  assert show(plt.entry(.Amd64, 1000, 1000 + 12 + 2147483648, 0, false)) == "overflow"
  assert show(plt.entry(.Amd64, 1000, 1000 + 16 + 2147483647, 0, true)) != "overflow"
  assert show(plt.entry(.Amd64, 1000, 1000 + 16 + 2147483648, 0, true)) == "overflow"
  assert show(plt.entry(.Amd64, 3000000000, 3000000000 + 12 - 2147483648, 0, false)) != "overflow"
  assert show(plt.entry(.Amd64, 3000000000, 3000000000 + 12 - 2147483649, 0, false)) == "overflow"
  assert show(plt.got_entry(.Amd64, 1000, 1000 + 6 + 2147483648, false)) == "overflow"
  assert show(plt.got_entry(.Amd64, 1000, 1000 + 10 + 2147483648, true)) == "overflow"
  assert show(plt.got_entry(.Amd64, 1000, 1000 + 6 + 2147483647, false)) != "overflow"
}

test amd64_header_range {
  # The push ends at plt+12 and names .got.plt+8; the jump ends at plt+18 and names .got.plt+16, so the jump is the
  # binding one going forward and the push going backward.
  assert show(plt.header(.Amd64, 1000, 1000 + 18 - 16 + 2147483647)) != "overflow"
  assert show(plt.header(.Amd64, 1000, 1000 + 18 - 16 + 2147483648)) == "overflow"
  assert show(plt.header(.Amd64, 3000000000, 3000000000 + 12 - 8 - 2147483648)) != "overflow"
  assert show(plt.header(.Amd64, 3000000000, 3000000000 + 12 - 8 - 2147483649)) == "overflow"
}

test amd64_negative_displacement_is_two_complement {
  let data = plt.entry(.Amd64, 8192, 4096, 0, false)?
  assert word_at(data, 8) == 4294967296 - (8192 + 12 - 4096)
}

test amd64_entry_index_must_fit_32_bits {
  assert show(plt.entry(.Amd64, 4096, 8192, 4294967295, false)) != "overflow"
  assert show(plt.entry(.Amd64, 4096, 8192, 4294967296, false)) == "overflow"
  assert show(plt.entry(.Amd64, 4096, 8192, -1, false)) == "overflow"
}

test arm64_adrp_page_range {
  # ADRP reaches 1048576 pages back and 1048575 pages forward of the instruction's page.
  let plt_at = 8589934592
  assert show(plt.entry(.Arm64, plt_at, plt_at + 1048575 * 4096, 0, false)) != "overflow"
  assert show(plt.entry(.Arm64, plt_at, plt_at + 1048576 * 4096, 0, false)) == "overflow"
  assert show(plt.entry(.Arm64, plt_at, plt_at - 1048576 * 4096, 0, false)) != "overflow"
  assert show(plt.entry(.Arm64, plt_at, plt_at - 1048577 * 4096, 0, false)) == "overflow"
  assert show(plt.got_entry(.Arm64, plt_at, plt_at + 1048576 * 4096, false)) == "overflow"
  assert show(plt.got_entry(.Arm64, plt_at, plt_at - 1048577 * 4096, false)) == "overflow"
  assert show(plt.got_entry(.Arm64, plt_at, plt_at + 1048575 * 4096, false)) != "overflow"
}

test arm64_header_measures_from_the_adrp_at_offset_8 {
  # The ADRP sits at plt+8 and names .got.plt+16, so the page of plt+8, not of plt, is the origin. With plt at 4088
  # the ADRP is at 4096, page 1; the slot must be 1048575 pages after it at most.
  let base = 4088
  let limit = 4096 + 1048575 * 4096
  assert show(plt.header(.Arm64, base, limit + 8 - 16)) != "overflow"
  assert show(plt.header(.Arm64, base, limit + 4096 + 8 - 16)) == "overflow"
}

test arm64_adrp_encodes_signed_pages {
  let forward = plt.entry(.Arm64, 4096, 4096 + 3 * 4096 + 8, 0, false)?
  assert adrp_pages(word_at(forward, 0)) == 3
  let back = plt.entry(.Arm64, 8 * 4096, 2 * 4096 + 16, 0, false)?
  assert adrp_pages(word_at(back, 0)) == -6
  let far = plt.entry(.Arm64, 8589934592, 8589934592 - 1048576 * 4096, 0, false)?
  assert adrp_pages(word_at(far, 0)) == -1048576
  let high = plt.entry(.Arm64, 8589934592, 8589934592 + 1048575 * 4096, 0, false)?
  assert adrp_pages(word_at(high, 0)) == 1048575
}

test arm64_slot_must_be_aligned {
  assert show(plt.entry(.Arm64, 4096, 8196, 0, false)) == "malformed"
  assert show(plt.got_entry(.Arm64, 4096, 8204, false)) == "malformed"
  assert show(plt.header(.Arm64, 4096, 8196)) == "malformed"
}

test arm64_bti_and_pac_entries_keep_the_wide_form {
  assert plt.entry_size(.Arm64, false, false) == 16
  assert plt.entry_size(.Arm64, true, false) == 24
  assert plt.entry_size(.Arm64, false, true) == 24
  assert plt.entry_size(.Amd64, true, true) == 16
  let landing = plt.entry(.Arm64, 4096, 8192, 0, true)?
  assert landing.len() == 24
  assert landing.hex().starts_with("5f2403d5")
  assert word_at(landing, 4) != 0
  let pac = plt.entry(.Arm64, 4096, 8192, 0, false, true)?
  assert pac.len() == 24
  assert word_at(pac, 12) == 3573752223
  assert word_at(pac, 16) == 3592356384
  let both = plt.entry(.Arm64, 4096, 8192, 0, true, true)?
  assert both.len() == 24
  assert both.hex().starts_with("5f2403d5")
  assert word_at(both, 16) == 3573752223
  assert word_at(both, 20) == 3592356384
  let got = plt.got_entry(.Arm64, 4096, 8192, true)?
  assert got.len() == 16
  assert got.hex().starts_with("5f2403d5")
}

test addresses_must_be_in_the_address_space {
  assert show(plt.header(.Amd64, -1, 4096)) == "overflow"
  assert show(plt.entry(.Amd64, 4096, -8, 0, false)) == "overflow"
  assert show(plt.got_entry(.Arm64, -4096, 4096, false)) == "overflow"
  assert show(plt.entry(.Arm64, 9223372036854775807, 4096, 0, false)) == "overflow"
}

test got_plt_refuses_bad_input {
  assert show(plt.got_plt(-1, 4096, 1)) == "overflow"
  assert show(plt.got_plt(4096, -1, 1)) == "overflow"
  assert show(plt.got_plt(4096, 4096, -1)) == "overflow"
}

test overflow_names_the_linker_section {
  match plt.entry(.Amd64, 1000, 1000 + 12 + 2147483648, 0, false) {
    Err(failure.LinkError.Overflow {input, section, ..}) => {
      assert input == "<linker>"
      assert section == ".plt"
    }
    else => assert false, "accepted"
  }
}

test batched_entries_match_individual_entries {
  assert plt.entries(.Amd64, 2102176, 2110888, 0)? == b""
  let x86 = plt.entries(.Amd64, 2102176, 2110888, 2)?
  assert x86 == bytes.concat([
    plt.entry(.Amd64, 2102208, 2110912, 0, false)?,
    plt.entry(.Amd64, 2102224, 2110920, 1, false)?,
  ])
  let arm = plt.entries(.Arm64, 4096, 8192, 3)?
  var arm_want: List[Bytes] = []
  for index in range(3) { arm_want += [plt.entry(.Arm64, 4096 + plt.entry_offset(index), 8192 + plt.slot_offset(index), index, false)?] }
  assert arm == bytes.concat(arm_want)
  let bti = plt.entries(.Arm64, 4096, 8192, 2, plt.WIDE_ENTRY_SIZE, false, true)?
  var bti_want: List[Bytes] = []
  for index in range(2) { bti_want += [plt.entry(.Arm64, 4096 + plt.entry_offset(index, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(index), index, false, false, true)?] }
  assert bti == bytes.concat(bti_want)
  let pac = plt.entries(.Arm64, 4096, 8192, 2, plt.WIDE_ENTRY_SIZE, true, false)?
  var pac_want: List[Bytes] = []
  for index in range(2) { pac_want += [plt.entry(.Arm64, 4096 + plt.entry_offset(index, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(index), index, false, true, false)?] }
  assert pac == bytes.concat(pac_want)
  assert show(plt.entries(.Arm64, 4096, 8196, 1)) == "malformed"
  assert show(plt.entries(.Amd64, 0, 3000000000, 1)) == "overflow"
}

test batched_entries_place_a_landing_pad_on_canonical_entries {
  let x86_endbr: Map[Bool] = {"32": true}
  let x86 = plt.entries(.Amd64, 2102176, 2110888, 2, plt.ENTRY_SIZE, false, false, x86_endbr)?
  assert x86 == bytes.concat([
    plt.entry(.Amd64, 2102208, 2110912, 0, true)?,
    plt.entry(.Amd64, 2102224, 2110920, 1, false)?,
  ])
  let arm_endbr: Map[Bool] = {"32": true}
  let arm_bti = plt.entries(.Arm64, 4096, 8192, 2, plt.WIDE_ENTRY_SIZE, false, true, arm_endbr)?
  assert arm_bti == bytes.concat([
    plt.entry(.Arm64, 4096 + plt.entry_offset(0, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(0), 0, true, false, true)?,
    plt.entry(.Arm64, 4096 + plt.entry_offset(1, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(1), 1, false, false, true)?,
  ])
  let arm_pac = plt.entries(.Arm64, 4096, 8192, 2, plt.WIDE_ENTRY_SIZE, true, true, arm_endbr)?
  assert arm_pac == bytes.concat([
    plt.entry(.Arm64, 4096 + plt.entry_offset(0, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(0), 0, true, true, true)?,
    plt.entry(.Arm64, 4096 + plt.entry_offset(1, plt.WIDE_ENTRY_SIZE), 8192 + plt.slot_offset(1), 1, false, true, true)?,
  ])
  let arm_no_bti = plt.entries(.Arm64, 4096, 8192, 2, plt.ENTRY_SIZE, false, false, arm_endbr)?
  assert arm_no_bti == plt.entries(.Arm64, 4096, 8192, 2)?
}
