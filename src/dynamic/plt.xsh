##! The procedure linkage table: `.plt`, `.plt.got` and the initial contents of `.got.plt`, for both processors.
##! Instruction forms and sizes follow the donor's `write_plt_header`, `write_plt_entry`, `write_pltgot_entry` and
##! `chunks/gotplt.rs` (MIT, mold). Functions take final addresses and return bytes; a displacement that does not
##! fit its instruction is `failure.LinkError.Overflow`, never a truncated encoding.

use src.contracts.failure
use src.contracts.request

## Bytes of the `.plt` header (entry 0).
export const HEADER_SIZE = 32
## Bytes of one lazy `.plt` entry without a landing pad or pointer authentication.
export const ENTRY_SIZE = 16
## Bytes of one lazy `.plt` entry on AArch64 with BTI or pointer authentication.
export const WIDE_ENTRY_SIZE = 24
## Bytes of one `.plt.got` entry.
export const GOT_ENTRY_SIZE = 16
## Bytes of one `.got.plt` word.
export const WORD_SIZE = 8
## Bytes of the three reserved `.got.plt` words: `.dynamic`, then two for the dynamic loader.
export const GOT_PLT_HEADER_SIZE = 24

const MIN32 = -2147483648
const MAX32 = 2147483647
const MOD32 = 4294967296
# AArch64 instruction words with their immediates zero.
const BTI_C = 3573752927
const AUTIA1716 = 3573752223
const STP_X16_X30 = 2847898608
const ADRP_X16 = 2415919120
const LDR_X17_X16 = 4181721617
const ADD_X16_X16 = 2432696848
const BR_X17 = 3592356384
const BRK = 3558898944
const PAGE = 4096
const PAGES_LIMIT = 1048576
const SECTION_PLT = ".plt"
const SECTION_PLT_GOT = ".plt.got"
const SECTION_GOT_PLT = ".got.plt"
const ADDRESS_LIMIT = 9223372036854775807

## The bytes of one lazy entry: 24 on AArch64 with BTI or pointer authentication, 16 otherwise.
export pure entry_size(machine: request.Machine, bti: Bool, pac: Bool) -> Int {
  match machine {
    request.Amd64 => ENTRY_SIZE
    request.Arm64 => if bti or pac { WIDE_ENTRY_SIZE } else { ENTRY_SIZE }
  }
}

## The offset of lazy entry `index` from the start of `.plt`, with entry stride bytes per entry.
export pure entry_offset(index: Int, stride: Int = ENTRY_SIZE) -> Int { HEADER_SIZE + index * stride }

## The offset of the `.got.plt` word of lazy entry `index` from the start of `.got.plt`.
export pure slot_offset(index: Int) -> Int { GOT_PLT_HEADER_SIZE + index * WORD_SIZE }

pure overflow(section: Str, at: Int, message: Str) -> failure.LinkError {
  failure.LinkError.Overflow(input: "<linker>", section: section, offset: at, message: f"{section}: {message}")
}

pure check_address(section: Str, what: Str, address: Int) -> Result[Int, failure.LinkError] {
  if address < 0 or address > ADDRESS_LIMIT - 4 * PAGE {
    Err(overflow(section, 0, f"{what} address {address} is outside the address space"))
  } else {
    Ok(address)
  }
}

pure pack(section: Str, at: Int, value: Int, width: Int) -> Result[Bytes, failure.LinkError] {
  match bytes.pack_le(value, width) {
    Ok(data) => Ok(data)
    Err(_) => Err(overflow(section, at, f"{value} does not fit in {width} bytes"))
  }
}

pure ints(values: List[Int]) -> Result[Bytes, failure.LinkError] {
  match bytes.from_ints(values) {
    Ok(data) => Ok(data)
    Err(_) => Err(overflow("<plt>", 0, "instruction byte out of range"))
  }
}

pure repeat(value: Int, count: Int) -> List[Int] {
  var out: List[Int] = []
  for _ in range(count) { out += [value] }
  out
}

# x86_64: 32-bit PC-relative displacement from the end of the instruction at `end`.
pure rel32(section: Str, what: Str, target: Int, end: Int) -> Result[Bytes, failure.LinkError] {
  let disp = target - end
  if disp < MIN32 or disp > MAX32 {
    Err(overflow(section, end, f"{what} is {disp} bytes away, outside the signed 32-bit range"))
  } else {
    pack(section, end, (disp + MOD32) % MOD32, 4)
  }
}

pure amd64_header(plt: Int, got_plt: Int) -> Result[Bytes, failure.LinkError] {
  let push = rel32(SECTION_PLT, ".got.plt[1]", got_plt + 8, plt + 12)?
  let jump = rel32(SECTION_PLT, ".got.plt[2]", got_plt + 16, plt + 18)?
  Ok(bytes.concat([ints([243, 15, 30, 250, 65, 83, 255, 53])?, push, ints([255, 37])?, jump, ints(repeat(204, 14))?]))
}

pure amd64_entry(plt: Int, slot: Int, index: Int, endbr: Bool) -> Result[Bytes, failure.LinkError] {
  let number = pack(SECTION_PLT, plt, index, 4)?
  if endbr {
    let jump = rel32(SECTION_PLT, ".got.plt slot", slot, plt + 16)?
    Ok(bytes.concat([ints([243, 15, 30, 250, 65, 187])?, number, ints([255, 37])?, jump]))
  } else {
    let jump = rel32(SECTION_PLT, ".got.plt slot", slot, plt + 12)?
    Ok(bytes.concat([ints([65, 187])?, number, ints([255, 37])?, jump, ints(repeat(204, 4))?]))
  }
}

pure amd64_got_entry(plt: Int, got: Int, endbr: Bool) -> Result[Bytes, failure.LinkError] {
  if endbr {
    let jump = rel32(SECTION_PLT_GOT, ".got slot", got, plt + 10)?
    Ok(bytes.concat([ints([243, 15, 30, 250, 255, 37])?, jump, ints(repeat(204, 6))?]))
  } else {
    let jump = rel32(SECTION_PLT_GOT, ".got slot", got, plt + 6)?
    Ok(bytes.concat([ints([255, 37])?, jump, ints(repeat(204, 10))?]))
  }
}

# arm64: `adrp x16` with the signed 21-bit page distance from `pc`'s page to `target`'s page.
pure adrp(section: Str, what: Str, pc: Int, target: Int) -> Result[Int, failure.LinkError] {
  let pages = ((target - target % PAGE) - (pc - pc % PAGE)) / PAGE
  if pages < -PAGES_LIMIT or pages >= PAGES_LIMIT {
    Err(overflow(section, pc, f"{what} is {pages} pages away, outside the ADRP range of +-1048576 pages"))
  } else {
    let field = (pages + 2 * PAGES_LIMIT) % (2 * PAGES_LIMIT)
    Ok(ADRP_X16 + (field % 4) * 536870912 + (field / 4) * 32)
  }
}

# `ldr x17, [x16, #lo12]` for an 8-byte slot at `target`.
pure ldr_lo12(section: Str, target: Int) -> Result[Int, failure.LinkError] {
  if target % WORD_SIZE != 0 {
    Err(failure.malformed("<linker>", f"{section}: slot address {target} is not 8-byte aligned"))
  } else {
    Ok(LDR_X17_X16 + (target % PAGE / WORD_SIZE) * 1024)
  }
}

# `add x16, x16, #lo12`.
pure add_lo12(target: Int) -> Int { ADD_X16_X16 + (target % PAGE) * 1024 }

pure words(section: Str, list: List[Int]) -> Result[Bytes, failure.LinkError] {
  var parts: List[Bytes] = []
  for word in list { parts += [pack(section, 0, word, 4)?] }
  Ok(bytes.concat(parts))
}

pure arm64_header(plt: Int, got_plt: Int) -> Result[Bytes, failure.LinkError] {
  let target = got_plt + 16
  let page = adrp(SECTION_PLT, ".got.plt[2]", plt + 8, target)?
  let load = ldr_lo12(SECTION_PLT, target)?
  words(SECTION_PLT, [BTI_C, STP_X16_X30, page, load, add_lo12(target), BR_X17, BRK, BRK])
}

pure arm64_entry(pc: Int, slot: Int, landing: Bool, pac: Bool, wide: Bool) -> Result[Bytes, failure.LinkError] {
  let offset = if landing { 4 } else { 0 }
  let width = if wide or landing or pac { WIDE_ENTRY_SIZE } else { ENTRY_SIZE }
  let page = adrp(SECTION_PLT, ".got.plt slot", pc + offset, slot)?
  let load = ldr_lo12(SECTION_PLT, slot)?
  let rest = if pac { [AUTIA1716, BR_X17, BRK] } else { [BR_X17, BRK, BRK] }
  var list: List[Int] = [page, load, add_lo12(slot)] + rest
  var wanted = (width - offset) / 4
  if wanted > list.len() { wanted = list.len() }
  var out: List[Int] = []
  if landing { out += [BTI_C] }
  for index in range(wanted) { out += [list[index]] }
  let _ = pc
  words(SECTION_PLT, out)
}

pure arm64_got_entry(pc: Int, got: Int, landing: Bool) -> Result[Bytes, failure.LinkError] {
  let offset = if landing { 4 } else { 0 }
  let page = adrp(SECTION_PLT_GOT, ".got slot", pc + offset, got)?
  let load = ldr_lo12(SECTION_PLT_GOT, got)?
  var out: List[Int] = []
  if landing { out += [BTI_C] }
  let list = [page, load, BR_X17, BRK]
  let wanted = (GOT_ENTRY_SIZE - offset) / 4
  for index in range(wanted) { out += [list[index]] }
  words(SECTION_PLT_GOT, out)
}

## `.plt` entry 0. It pushes `.got.plt[1]` and jumps through `.got.plt[2]`; `plt` and `got_plt` are the section addresses.
export pure header(machine: request.Machine, plt: Int, got_plt: Int) -> Result[Bytes, failure.LinkError] {
  let _ = check_address(SECTION_PLT, "section", plt)?
  let _ = check_address(SECTION_GOT_PLT, "section", got_plt)?
  match machine {
    request.Amd64 => amd64_header(plt, got_plt)
    request.Arm64 => arm64_header(plt, got_plt)
  }
}

## One lazy `.plt` entry at address `plt`, whose `.got.plt` word is at `slot` and whose relocation is number `index`
## of `.rela.plt`. `endbr` adds the x86_64 `endbr64` that a canonical entry needs when its address is taken, or the
## AArch64 `bti c` landing pad. `pac` signs the AArch64 entry with `autia1716`; `wide` reserves the 24-byte AArch64
## entry box when BTI is enabled even without a landing pad.
export pure entry(machine: request.Machine, plt: Int, slot: Int, index: Int, endbr: Bool, pac: Bool = false, wide: Bool = false) -> Result[Bytes, failure.LinkError] {
  let _ = check_address(SECTION_PLT, "entry", plt)?
  let _ = check_address(SECTION_GOT_PLT, "slot", slot)?
  match machine {
    request.Amd64 => amd64_entry(plt, slot, index, endbr)
    request.Arm64 => arm64_entry(plt, slot, endbr, pac, wide)
  }
}

## The bytes of `count` lazy `.plt` entries at `plt`, with `.got.plt` at `got_plt`, stride bytes each. `pac` and `bti`
## have the meaning they have in entry(). endbr_offsets holds the entry offsets that need a landing pad: endbr64 on
## x86-64, and `bti c` on AArch64 when bti is set.
export pure entries(machine: request.Machine, plt: Int, got_plt: Int, count: Int, stride: Int = ENTRY_SIZE, pac: Bool = false, bti: Bool = false, endbr_offsets: Map[Bool] = {}) -> Result[Bytes, failure.LinkError] {
  let _ = check_address(SECTION_PLT, "section", plt)?
  let _ = check_address(SECTION_GOT_PLT, "section", got_plt)?
  if count <= 0 { return Ok(b"") }
  let last_entry = plt + entry_offset(count - 1, stride)
  let last_slot = got_plt + slot_offset(count - 1)
  let _ = check_address(SECTION_PLT, "entry", last_entry)?
  let _ = check_address(SECTION_GOT_PLT, "slot", last_slot)?
  match machine {
    request.Amd64 => {
      var parts: List[Bytes] = []
      for index in range(count) {
        let offset = entry_offset(index, stride)
        let canonical = endbr_offsets.get(f"{offset}") ?? false
        parts += [amd64_entry(plt + offset, got_plt + slot_offset(index), index, canonical)?]
      }
      Ok(bytes.concat(parts))
    }
    request.Arm64 => {
      let width = if pac or bti { WIDE_ENTRY_SIZE } else { ENTRY_SIZE }
      var parts: List[Bytes] = []
      for index in range(count) {
        let offset = entry_offset(index, stride)
        let at = plt + offset
        let slot = got_plt + slot_offset(index)
        let landing = bti and (endbr_offsets.get(f"{offset}") ?? false)
        let pad = if landing { 4 } else { 0 }
        let wanted = (width - pad) / 4
        if slot % WORD_SIZE != 0 { return Err(failure.malformed("<linker>", f"{SECTION_PLT}: slot address {slot} is not 8-byte aligned")) }
        let pages = ((slot - slot % PAGE) - (at + pad - (at + pad) % PAGE)) / PAGE
        if pages < -PAGES_LIMIT or pages >= PAGES_LIMIT { return Err(overflow(SECTION_PLT, at, f".got.plt slot is {pages} pages away, outside the ADRP range of +-1048576 pages")) }
        let field = (pages + 2 * PAGES_LIMIT) % (2 * PAGES_LIMIT)
        let page = ADRP_X16 + (field % 4) * 536870912 + (field / 4) * 32
        let load = LDR_X17_X16 + (slot % PAGE / WORD_SIZE) * 1024
        let add = ADD_X16_X16 + (slot % PAGE) * 1024
        let rest = if pac { [AUTIA1716, BR_X17, BRK] } else { [BR_X17, BRK, BRK] }
        let list = [page, load, add] + rest
        var out: List[Int] = []
        if landing { out += [BTI_C] }
        for position in range(wanted) { out += [list[position]] }
        var words64: List[Bytes] = []
        for position, word in out { words64 += [pack(SECTION_PLT, at + position * 4, word, 4)?] }
        parts += [bytes.concat(words64)]
      }
      Ok(bytes.concat(parts))
    }
  }
}

## One `.plt.got` entry at address `plt`, jumping through the `.got` word at `got`. `endbr` adds the x86_64 `endbr64`
## of a taken ifunc address, or the AArch64 `bti c` landing pad.
export pure got_entry(machine: request.Machine, plt: Int, got: Int, endbr: Bool) -> Result[Bytes, failure.LinkError] {
  let _ = check_address(SECTION_PLT_GOT, "entry", plt)?
  let _ = check_address(SECTION_PLT_GOT, "slot", got)?
  match machine {
    request.Amd64 => amd64_got_entry(plt, got, endbr)
    request.Arm64 => arm64_got_entry(plt, got, endbr)
  }
}

## The initial `.got.plt`: the address of `.dynamic`, two zero words, then `count` words that each hold the address
## of the `.plt` header, so that an unresolved entry reaches the resolver.
export pure got_plt(dynamic: Int, plt: Int, count: Int) -> Result[Bytes, failure.LinkError] {
  let _ = check_address(SECTION_GOT_PLT, ".dynamic", dynamic)?
  let _ = check_address(SECTION_GOT_PLT, "plt", plt)?
  if count < 0 {
    return Err(overflow(SECTION_GOT_PLT, 0, f"entry count {count} is negative"))
  }
  var parts: List[Bytes] = [pack(SECTION_GOT_PLT, 0, dynamic, 8)?, pack(SECTION_GOT_PLT, 8, 0, 8)?, pack(SECTION_GOT_PLT, 16, 0, 8)?]
  let target = pack(SECTION_GOT_PLT, 24, plt, 8)?
  for _ in range(count) { parts += [target] }
  Ok(bytes.concat(parts))
}
