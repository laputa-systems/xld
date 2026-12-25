##! Packed dynamic relocations: RELR (`-z pack-relative-relocs`, `--pack-dyn-relocs=relr`)
##! and the Android APS2 stream (`--pack-dyn-relocs=android`).
##! The encodings follow the donor's `relrdyn` and `reldyn` chunks (MIT, mold).

use src.contracts.failure

const WORD = 8
const BITMAP_SPAN = 504
const ADDRESS_LIMIT = 4611686018427387904
const SYMBOL_LIMIT = 2147483648
const KIND_LIMIT = 4294967296
const MASK32 = 4294967295
const GROUPED_BY_INFO = 1
const GROUPED_BY_OFFSET_DELTA = 2
const HAS_ADDEND = 8

## The RELR words as little-endian bytes, and the addresses that cannot be packed, in input order.
export type Relr = {data: Bytes, unpacked: List[Int]}

## One RELA relocation to pack as APS2. `sym` is the dynamic symbol index and `kind` the relocation type.
export type Rela = {offset: Int, sym: Int, kind: Int, addend: Int}

pure out_of_range(what: Str, value: Int) -> failure.LinkError {
  failure.LinkError.Limit(limit: what, message: f"packed relocations: {what} {value} is out of range")
}

# Every value passed is masked or checked to 0..255, so the error arm is unreachable.
pure from_bytes_values(values: List[Int]) -> Bytes {
  match bytes.from_ints(values) {
    Ok(b) => b
    Err(_) => b""
  }
}

# A 64-bit word that may have its top bit set, so it is cut into bytes with logical shifts.
pure word_bytes(value: Int) -> Bytes {
  from_bytes_values([value.word_shr(i * 8).word_and(255) for i in range(8)])
}

## Packs ascending 8-byte aligned addresses into RELR words: a start address, then bitmaps of the
## 63 words after it, as many as the addresses need. An address that is not 8-byte aligned cannot
## be expressed and is returned in `unpacked` for an ordinary relocation. Input that is not ascending
## still decodes to the same addresses in the same order, but packs less well.
export pure relr(addresses: List[Int]) -> Result[Relr, failure.LinkError] {
  var aligned: List[Int] = []
  var unpacked: List[Int] = []
  for address in addresses {
    if address < 0 or address >= ADDRESS_LIMIT { return Err(out_of_range("address", address)) }
    if address % WORD == 0 { aligned += [address] } else { unpacked += [address] }
  }
  var parts: List[Bytes] = []
  let count = aligned.len()
  var i = 0
  while i < count {
    let first = aligned[i]
    parts += [word_bytes(first)]
    var base = first + WORD
    i += 1
    var more = true
    while more {
      var bits = 0
      var going = true
      while going and i < count {
        let delta = aligned[i] - base
        if delta >= 0 and delta < BITMAP_SPAN {
          bits = bits.word_or(1.word_shl(delta / WORD))
          i += 1
        } else {
          going = false
        }
      }
      if bits == 0 {
        more = false
      } else {
        parts += [word_bytes(bits.word_shl(1).word_or(1))]
        base += BITMAP_SPAN
      }
    }
  }
  Ok(Relr(data: bytes.concat(parts), unpacked: unpacked))
}

# Signed LEB128 of a 64-bit value.
pure sleb(value: Int) -> List[Int] {
  var rest = value
  var out: List[Int] = []
  var going = true
  while going {
    let low = rest.word_and(127)
    rest = rest.word_sar(7)
    let sign = low.word_and(64) != 0
    if (rest == 0 and !sign) or (rest == -1 and sign) {
      out += [low]
      going = false
    } else {
      out += [low.word_or(128)]
    }
  }
  out
}

pure checked(relocs: List[Rela]) -> Result[Int, failure.LinkError] {
  for r in relocs {
    if r.offset < 0 or r.offset >= ADDRESS_LIMIT { return Err(out_of_range("offset", r.offset)) }
    if r.sym < 0 or r.sym >= SYMBOL_LIMIT { return Err(out_of_range("symbol index", r.sym)) }
    if r.kind < 0 or r.kind >= KIND_LIMIT { return Err(out_of_range("relocation type", r.kind)) }
    if r.addend <= -ADDRESS_LIMIT or r.addend >= ADDRESS_LIMIT { return Err(out_of_range("addend", r.addend)) }
  }
  Ok(relocs.len())
}

pure info_of(r: Rela) -> Int { r.sym.word_shl(32).word_or(r.kind) }

## Packs RELA relocations as an APS2 stream: `APS2`, the count and a zero start offset, then groups.
## Relocations are ordered by type, symbol and offset, and runs with one type, symbol and offset
## stride share a group header. The order of the input does not change the bytes.
export pure android(relocs: List[Rela]) -> Result[Bytes, failure.LinkError] {
  let count = checked(relocs)?
  let sorted = relocs |> sort-by .offset |> sort-by .sym |> sort-by .kind
  var numbers: List[Int] = sleb(count) + sleb(0)
  var previous_offset = 0
  var previous_addend = 0
  var i = 0
  while i < count {
    let delta = sorted[i].offset - previous_offset
    let info = info_of(sorted[i])
    var j = i + 1
    while j < count and info_of(sorted[j]) == info and sorted[j].offset - sorted[j - 1].offset == delta {
      j += 1
    }
    let flags = if j - i > 1 { GROUPED_BY_INFO + GROUPED_BY_OFFSET_DELTA + HAS_ADDEND } else { HAS_ADDEND }
    numbers += sleb(j - i) + sleb(flags) + sleb(delta) + sleb(info)
    for k in range(j - i) {
      let addend = sorted[i + k].addend
      numbers += sleb(addend - previous_addend)
      previous_addend = addend
    }
    previous_offset = sorted[j - 1].offset
    i = j
  }
  Ok(bytes.concat([b"APS2", from_bytes_values(numbers)]))
}
