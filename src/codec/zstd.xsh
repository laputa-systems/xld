##! Decompresses zstd frames (RFC 8878), the format of an SHF_COMPRESSED section with ch_type ELFCOMPRESS_ZSTD.
##!
##! Every read is bounded by the section's declared size and the caller's expected size. Malformed streams
##! return failure.malformed and never a runtime failure.

use src.codec.xxh64
use src.codec.zstd_format as format
use src.contracts.failure

const MAGIC = 4247762216
const SKIPPABLE_LOW = 407710288
const SKIPPABLE_HIGH = 407710303
const MAX_BLOCK_SIZE = 131072
const MAX_HUFFMAN_BITS = 11
const MAX_OFFSET_CODE = 31
const MAX_LITERAL_CODE = 35
const MAX_MATCH_CODE = 52

type Bits = {value: Int, position: Int}
type FseTable = {log: Int, entries: List[format.FseEntry]}
type FseChoice = {rle: Int?, table: FseTable?}
type HuffEntry = {symbol: Int, bits: Int}
type HuffTable = {bits: Int, entries: List[HuffEntry]}
type Scratch = {huff: HuffTable?, ll: FseChoice, of: FseChoice, ml: FseChoice, history: List[Int]}
type Sequence = {ll: Int, ml: Int, of: Int}
type Literals = {literals: List[Int], used: Int, huff: HuffTable?}
type Sequences = {sequences: List[Sequence], ll: FseChoice, of: FseChoice, ml: FseChoice}
type Executed = {output: List[Int], history: List[Int]}
type BuiltHuff = {table: HuffTable, used: Int}
type BuiltFse = {table: FseTable, used: Int}
type ChoiceBuilt = {choice: FseChoice, used: Int}
type Ranges = {lo: Int, hi: Int}

pure empty_choice() -> FseChoice {
  FseChoice(rle: null, table: null)
}

pure read_le(name: Str, data: Bytes, at: Int, width: Int, what: Str) -> Result[Int, failure.LinkError] {
  if at < 0 or width < 0 or width > 8 or at > data.len() or width > data.len() - at {
    return Err(failure.malformed(name, f"{what} lies past the end of the zstd stream"))
  }
  var value = 0
  var shift = 0
  for index in range(width) {
    value = value.word_or((data.byte_at(at + index) ?? 0).word_shl(shift))
    shift += 8
  }
  Ok(value)
}

pure forward_take(name: Str, data: Bytes, position: Int, count: Int) -> Result[Bits, failure.LinkError] {
  if count < 0 or count > 32 or position < 0 or position > data.len() * 8 or count > data.len() * 8 - position {
    return Err(failure.malformed(name, "a zstd stream is truncated"))
  }
  var value = 0
  var bit = 0
  while bit < count {
    let at = position + bit
    let byte = data.byte_at(at / 8) ?? 0
    let part = byte.word_shr(at % 8).word_and(1)
    value = value.word_or(part.word_shl(bit))
    bit += 1
  }
  Ok(Bits(value: value, position: position + count))
}

pure back_take(data: Bytes, position: Int, count: Int) -> Bits {
  if count == 0 { return Bits(value: 0, position: position) }
  let total = data.len() * 8
  var rest = count
  var at = position
  var value = 0
  while rest > 0 {
    if at >= total {
      at += rest
      rest = 0
    } else {
      let byte_index = data.len() - 1 - at / 8
      let shift = 7 - at % 8
      let available = shift + 1
      let take = if rest < available { rest } else { available }
      let byte = data.byte_at(byte_index) ?? 0
      let chunk = byte.word_shr(shift - take + 1).word_and(1.word_shl(take) - 1)
      value = value.word_or(chunk.word_shl(rest - take))
      at += take
      rest -= take
    }
  }
  Bits(value: value, position: at)
}

pure fse_read(name: Str, data: Bytes, max_log: Int, max_symbol: Int) -> Result[BuiltFse, failure.LinkError] {
  let head = forward_take(name, data, 0, 4)?
  let log = 5 + head.value
  if log > max_log { return Err(failure.malformed(name, "a zstd table has an accuracy log too big")) }
  let sum = 1.word_shl(log)
  var position = head.position
  var probabilities: List[Int] = []
  var counter = 0
  while counter < sum {
    let remaining = sum - counter + 1
    let width = format.bit_length(remaining)
    let read = forward_take(name, data, position, width)?
    position = read.position
    let unchecked = read.value
    let low = (1.word_shl(width) - 1) - remaining
    let mask = 1.word_shl(width - 1) - 1
    let small = unchecked.word_and(mask)
    var value = unchecked
    if small < low {
      position -= 1
      value = small
    } else if unchecked > mask {
      value = unchecked - low
    }
    let probability = value - 1
    probabilities += [probability]
    if probability != 0 {
      counter += if probability > 0 { probability } else { 1 }
    } else {
      var skipping = true
      while skipping {
        let skip = forward_take(name, data, position, 2)?
        position = skip.position
        for _ in range(skip.value) { probabilities += [0] }
        if probabilities.len() > max_symbol + 1 { return Err(failure.malformed(name, "a zstd table has too many symbols")) }
        if skip.value != 3 { skipping = false }
      }
    }
  }
  if counter != sum { return Err(failure.malformed(name, "a zstd table probabilities do not add up")) }
  if probabilities.len() > max_symbol + 1 { return Err(failure.malformed(name, "a zstd table has too many symbols")) }
  let entries = format.fse_build(name, log, probabilities, max_symbol)?
  Ok(BuiltFse(table: FseTable(log: log, entries: entries), used: (position + 7) / 8))
}

pure huff_from_weights(name: Str, weights: List[Int]) -> Result[HuffTable, failure.LinkError] {
  var sum = 0
  for weight in weights {
    if weight > MAX_HUFFMAN_BITS { return Err(failure.malformed(name, "a zstd Huffman weight is too big")) }
    if weight > 0 { sum += 1.word_shl(weight - 1) }
  }
  if sum == 0 { return Err(failure.malformed(name, "a zstd Huffman table has no weights")) }
  let top = format.bit_length(sum)
  if top > MAX_HUFFMAN_BITS { return Err(failure.malformed(name, "a zstd Huffman table is too deep")) }
  let leftover = 1.word_shl(top) - sum
  if leftover <= 0 or leftover.word_and(leftover - 1) != 0 {
    return Err(failure.malformed(name, "a zstd Huffman table is incomplete"))
  }
  let last_weight = format.bit_length(leftover)
  var bits = [0 for _ in range(weights.len() + 1)]
  for symbol, weight in weights {
    if weight > 0 { bits[symbol] = top + 1 - weight }
  }
  bits[weights.len()] = top + 1 - last_weight
  var ranks = [0 for _ in range(top + 1)]
  for width in bits {
    if width < 0 or width > top { return Err(failure.malformed(name, "a zstd Huffman code is too long")) }
    ranks[width] += 1
  }
  var starts = [0 for _ in range(top + 1)]
  starts[top] = 0
  var width = top
  while width >= 1 {
    starts[width - 1] = starts[width] + ranks[width] * 1.word_shl(top - width)
    width -= 1
  }
  if starts[0] != 1.word_shl(top) { return Err(failure.malformed(name, "a zstd Huffman table does not fill its codes")) }
  let size = 1.word_shl(top)
  var entries = [HuffEntry(symbol: 0, bits: 0) for _ in range(size)]
  for symbol, code_bits in bits {
    if code_bits != 0 {
      let start = starts[code_bits]
      let span = 1.word_shl(top - code_bits)
      if start + span > size { return Err(failure.malformed(name, "a zstd Huffman table overflows")) }
      for offset in range(span) {
        entries[start + offset] = HuffEntry(symbol: symbol, bits: code_bits)
      }
      starts[code_bits] = start + span
    }
  }
  Ok(HuffTable(bits: top, entries: entries))
}

pure huff_build(name: Str, source: Bytes) -> Result[BuiltHuff, failure.LinkError> {
  if source.len() == 0 { return Err(failure.malformed(name, "a zstd Huffman table is truncated")) }
  let header = source.byte_at(0) ?? 0
  var weights: List[Int] = []
  var used = 0
  if header < 128 {
    let length = header
    if length > source.len() - 1 { return Err(failure.malformed(name, "a zstd Huffman table is truncated")) }
    let body = source.slice(1, length: source.len() - 1)
    let built = fse_read(name, body, 6, 255)?
    if built.used > length { return Err(failure.malformed(name, "a zstd Huffman table uses too many bytes")) }
    let compressed = body.slice(built.used, length: length - built.used)
    var state1 = 0
    var state2 = 0
    var at = 0
    var found = false
    var tries = 0
    while tries < 8 and !found {
      let bit = back_take(compressed, at, 1)
      at = bit.position
      tries += 1
      if bit.value == 1 { found = true }
    }
    if !found { return Err(failure.malformed(name, "a zstd weight stream has no end marker")) }
    let first = back_take(compressed, at, built.table.log)
    at = first.position
    state1 = first.value
    let second = back_take(compressed, at, built.table.log)
    at = second.position
    state2 = second.value
    if state1 >= built.table.entries.len() or state2 >= built.table.entries.len() {
      return Err(failure.malformed(name, "a zstd weight stream starts outside its table"))
    }
    var done = false
    while !done {
      weights += [built.table.entries[state1].symbol]
      let next1 = back_take(compressed, at, built.table.entries[state1].bits)
      at = next1.position
      state1 = built.table.entries[state1].base + next1.value
      if state1 >= built.table.entries.len() { return Err(failure.malformed(name, "a zstd weight stream leaves its table")) }
      if compressed.len() * 8 - at <= -1 {
        weights += [built.table.entries[state2].symbol]
        done = true
      } else {
        weights += [built.table.entries[state2].symbol]
        let next2 = back_take(compressed, at, built.table.entries[state2].bits)
        at = next2.position
        state2 = built.table.entries[state2].base + next2.value
        if state2 >= built.table.entries.len() { return Err(failure.malformed(name, "a zstd weight stream leaves its table")) }
        if compressed.len() * 8 - at <= -1 {
          weights += [built.table.entries[state1].symbol]
          done = true
        } else if weights.len() > 255 {
          return Err(failure.malformed(name, "a zstd Huffman table has too many weights"))
        }
      }
    }
    used = 1 + length
  } else {
    let count = header - 127
    let bytes_needed = (count + 1) / 2
    if bytes_needed > source.len() - 1 { return Err(failure.malformed(name, "a zstd Huffman table is truncated")) }
    for index in range(count) {
      let byte = source.byte_at(1 + index / 2) ?? 0
      weights += [if index % 2 == 0 { byte.word_shr(4) } else { byte.word_and(15) }]
    }
    used = 1 + bytes_needed
  }
  let table = huff_from_weights(name, weights)?
  Ok(BuiltHuff(table: table, used: used))
}

pure huff_stream(name: Str, table: HuffTable, code_bytes: Bytes, out: List[Int], limit: Int) -> Result[List[Int], failure.LinkError] {
  var at = 0
  var found = false
  var tries = 0
  while tries < 8 and !found {
    let bit = back_take(code_bytes, at, 1)
    at = bit.position
    tries += 1
    if bit.value == 1 { found = true }
  }
  if !found { return Err(failure.malformed(name, "a zstd literal stream has no end marker")) }
  let total = code_bytes.len() * 8
  let first = back_take(code_bytes, at, table.bits)
  var state = first.value
  at = first.position
  let mask = 1.word_shl(table.bits) - 1
  var result = out
  while total - at > -table.bits {
    if state < 0 or state >= table.entries.len() { return Err(failure.malformed(name, "a zstd literal code is outside its table")) }
    let entry = table.entries[state]
    if entry.bits <= 0 { return Err(failure.malformed(name, "a zstd literal code has no width")) }
    result += [entry.symbol]
    if result.len() > limit { return Err(failure.malformed(name, "a zstd block produces too many literals")) }
    let next = back_take(code_bytes, at, entry.bits)
    at = next.position
    state = state.word_shl(entry.bits).word_or(next.value).word_and(mask)
  }
  if total - at != -table.bits {
    return Err(failure.malformed(name, "a zstd literal stream is not one code wide"))
  }
  Ok(result)
}

pure literals_section(name: Str, block: Bytes, scratch: Scratch) -> Result[Literals, failure.LinkError> {
  if block.len() == 0 { return Err(failure.malformed(name, "a zstd block has no literals header")) }
  let first = block.byte_at(0) ?? 0
  let kind = first.word_and(3)
  let format = first.word_shr(2).word_and(3)
  if kind == 0 or kind == 1 {
    var length = 1
    var regenerated = 0
    if format == 0 or format == 2 {
      regenerated = first.word_shr(3)
      length = 1
    } else if format == 1 {
      if block.len() < 2 { return Err(failure.malformed(name, "a zstd literals header is truncated")) }
      regenerated = first.word_shr(4) + (block.byte_at(1) ?? 0) * 16
      length = 2
    } else {
      if block.len() < 3 { return Err(failure.malformed(name, "a zstd literals header is truncated")) }
      regenerated = first.word_shr(4) + (block.byte_at(1) ?? 0) * 16 + (block.byte_at(2) ?? 0) * 4096
      length = 3
    }
    if regenerated > MAX_BLOCK_SIZE { return Err(failure.malformed(name, "a zstd literals section is too large")) }
    if kind == 0 {
      if length + regenerated > block.len() { return Err(failure.malformed(name, "a zstd raw literals section is truncated")) }
      let literals = [(block.byte_at(length + index) ?? 0) for index in range(regenerated)]
      return Ok(Literals(literals: literals, used: length + regenerated, huff: scratch.huff))
    }
    if length >= block.len() { return Err(failure.malformed(name, "a zstd RLE literals section is truncated")) }
    let byte = block.byte_at(length) ?? 0
    let literals = [byte for _ in range(regenerated)]
    return Ok(Literals(literals: literals, used: length + 1, huff: scratch.huff))
  }
  var length = 0
  var regenerated = 0
  var compressed = 0
  var streams = 1
  if format == 0 or format == 1 {
    if block.len() < 3 { return Err(failure.malformed(name, "a zstd literals header is truncated")) }
    let one = block.byte_at(1) ?? 0
    let two = block.byte_at(2) ?? 0
    regenerated = first.word_shr(4) + one.word_and(63) * 16
    compressed = one.word_shr(6) + two * 4
    streams = if format == 0 { 1 } else { 4 }
    length = 3
  } else if format == 2 {
    if block.len() < 4 { return Err(failure.malformed(name, "a zstd literals header is truncated")) }
    let one = block.byte_at(1) ?? 0
    let two = block.byte_at(2) ?? 0
    let three = block.byte_at(3) ?? 0
    regenerated = first.word_shr(4) + one * 16 + two.word_and(3) * 4096
    compressed = two.word_shr(2) + three * 64
    streams = 4
    length = 4
  } else {
    if block.len() < 5 { return Err(failure.malformed(name, "a zstd literals header is truncated")) }
    let one = block.byte_at(1) ?? 0
    let two = block.byte_at(2) ?? 0
    let three = block.byte_at(3) ?? 0
    let four = block.byte_at(4) ?? 0
    regenerated = first.word_shr(4) + one * 16 + two.word_and(63) * 4096
    compressed = two.word_shr(6) + three * 4 + four * 1024
    streams = 4
    length = 5
  }
  if regenerated > MAX_BLOCK_SIZE { return Err(failure.malformed(name, "a zstd literals section is too large")) }
  if compressed > block.len() - length { return Err(failure.malformed(name, "a zstd literals section is truncated")) }
  let body = block.slice(length, length: compressed)
  var huff = scratch.huff
  var tree_bytes = 0
  if kind == 2 {
    let built = huff_build(name, body)?
    huff = built.table
    tree_bytes = built.used
    if tree_bytes > compressed { return Err(failure.malformed(name, "a zstd Huffman table is larger than its literals")) }
  } else if huff == null {
    return Err(failure.malformed(name, "a zstd literal section has no Huffman table"))
  }
  if huff == null { return Err(failure.malformed(name, "a zstd literals section has no Huffman table")) }
  let table = huff
  let rest = body.slice(tree_bytes, length: compressed - tree_bytes)
  var literals: List[Int] = []
  if streams == 4 {
    if rest.len() < 6 { return Err(failure.malformed(name, "a zstd literal jump table is truncated")) }
    let jump1 = read_le(name, rest, 0, 2, "a zstd literal jump table")?.word_and(65535)
    let jump2 = jump1 + read_le(name, rest, 2, 2, "a zstd literal jump table")?.word_and(65535)
    let jump3 = jump2 + read_le(name, rest, 4, 2, "a zstd literal jump table")?.word_and(65535)
    let available = rest.len() - 6
    if jump1 > jump2 or jump2 > jump3 or jump3 > available {
      return Err(failure.malformed(name, "a zstd literal jump table lies outside the block"))
    }
    let one = rest.slice(6, length: jump1)
    let two = rest.slice(6 + jump1, length: jump2 - jump1)
    let three = rest.slice(6 + jump2, length: jump3 - jump2)
    let four = rest.slice(6 + jump3, length: available - jump3)
    literals = huff_stream(name, table, one, literals, regenerated)?
    literals = huff_stream(name, table, two, literals, regenerated)?
    literals = huff_stream(name, table, three, literals, regenerated)?
    literals = huff_stream(name, table, four, literals, regenerated)?
  } else {
    literals = huff_stream(name, table, rest, literals, regenerated)?
  }
  if literals.len() != regenerated {
    return Err(failure.malformed(name, "a zstd literals section decodes to the wrong size"))
  }
  Ok(Literals(literals: literals, used: length + compressed, huff: huff))
}

pure choose_table(name: Str, mode: Int, rest: Bytes, max_log: Int, max_symbol: Int, default_log: Int, defaults: List[Int], current: FseChoice) -> Result[ChoiceBuilt, failure.LinkError> {
  if mode == 0 {
    let entries = format.fse_build(name, default_log, defaults, max_symbol)?
    return Ok(ChoiceBuilt(choice: FseChoice(rle: null, table: FseTable(log: default_log, entries: entries)), used: 0))
  }
  if mode == 1 {
    if rest.len() == 0 { return Err(failure.malformed(name, "a zstd RLE table is missing")) }
    let byte = rest.byte_at(0) ?? 0
    if byte > max_symbol { return Err(failure.malformed(name, "a zstd RLE table names a symbol out of range")) }
    return Ok(ChoiceBuilt(choice: FseChoice(rle: byte, table: current.table), used: 1))
  }
  if mode == 2 {
    let built = fse_read(name, rest, max_log, max_symbol)?
    return Ok(ChoiceBuilt(choice: FseChoice(rle: null, table: built.table), used: built.used))
  }
  Ok(ChoiceBuilt(choice: current, used: 0))
}

pure sequences_section(name: Str, data: Bytes, scratch: Scratch) -> Result[Sequences, failure.LinkError> {
  if data.len() == 0 { return Err(failure.malformed(name, "a zstd sequence section is missing")) }
  let first = data.byte_at(0) ?? 0
  var count = 0
  var modes = 0
  var length = 0
  if first == 0 {
    count = 0
    length = 1
  } else if first <= 127 {
    if data.len() < 2 { return Err(failure.malformed(name, "a zstd sequence header is truncated")) }
    count = first
    modes = data.byte_at(1) ?? 0
    length = 2
  } else if first <= 254 {
    if data.len() < 2 { return Err(failure.malformed(name, "a zstd sequence header is truncated")) }
    count = (first - 128) * 256 + (data.byte_at(1) ?? 0)
    length = 2
    if count != 0 {
      if data.len() < 3 { return Err(failure.malformed(name, "a zstd sequence header is truncated")) }
      modes = data.byte_at(2) ?? 0
      length = 3
    }
  } else {
    if data.len() < 4 { return Err(failure.malformed(name, "a zstd sequence header is truncated")) }
    count = (data.byte_at(1) ?? 0) + (data.byte_at(2) ?? 0) * 256 + 32512
    modes = data.byte_at(3) ?? 0
    length = 4
  }
  var ll = scratch.ll
  var of = scratch.of
  var ml = scratch.ml
  if count == 0 {
    if data.len() != length { return Err(failure.malformed(name, "a zstd empty sequence section has trailing bytes")) }
    return Ok(Sequences(sequences: [], ll: ll, of: of, ml: ml))
  }
  var at = length
  let ll_mode = modes.word_shr(6).word_and(3)
  let of_mode = modes.word_shr(4).word_and(3)
  let ml_mode = modes.word_shr(2).word_and(3)
  if at > data.len() { return Err(failure.malformed(name, "a zstd sequence table is truncated")) }
  let ll_result = choose_table(name, ll_mode, data.slice(at, length: data.len() - at), 9, MAX_LITERAL_CODE, 6, format.LL_DEFAULT, ll)?
  ll = ll_result.choice
  at += ll_result.used
  if at > data.len() { return Err(failure.malformed(name, "a zstd sequence table is truncated")) }
  let of_result = choose_table(name, of_mode, data.slice(at, length: data.len() - at), 8, MAX_OFFSET_CODE, 5, format.OF_DEFAULT, of)?
  of = of_result.choice
  at += of_result.used
  if at > data.len() { return Err(failure.malformed(name, "a zstd sequence table is truncated")) }
  let ml_result = choose_table(name, ml_mode, data.slice(at, length: data.len() - at), 9, MAX_MATCH_CODE, 6, format.ML_DEFAULT, ml)?
  ml = ml_result.choice
  at += ml_result.used
  if at > data.len() { return Err(failure.malformed(name, "a zstd sequence table is truncated")) }
  let code_bytes = data.slice(at, length: data.len() - at)
  var bit_at = 0
  var found = false
  var tries = 0
  while tries < 8 and !found {
    let bit = back_take(code_bytes, bit_at, 1)
    bit_at = bit.position
    tries += 1
    if bit.value == 1 { found = true }
  }
  if !found { return Err(failure.malformed(name, "a zstd sequence stream has no end marker")) }
  let ll_rle = ll.rle
  let of_rle = of.rle
  let ml_rle = ml.rle
  let ll_table = ll.table
  let of_table = of.table
  let ml_table = ml.table
  var ll_state = 0
  var of_state = 0
  var ml_state = 0
  if ll_rle == null {
    if ll_table == null { return Err(failure.malformed(name, "a zstd sequence table is not defined")) }
    let table = ll_table
    let read = back_take(code_bytes, bit_at, table.log)
    bit_at = read.position
    ll_state = read.value
    if ll_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state is outside its table")) }
  }
  if of_rle == null {
    if of_table == null { return Err(failure.malformed(name, "a zstd sequence table is not defined")) }
    let table = of_table
    let read = back_take(code_bytes, bit_at, table.log)
    bit_at = read.position
    of_state = read.value
    if of_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state is outside its table")) }
  }
  if ml_rle == null {
    if ml_table == null { return Err(failure.malformed(name, "a zstd sequence table is not defined")) }
    let table = ml_table
    let read = back_take(code_bytes, bit_at, table.log)
    bit_at = read.position
    ml_state = read.value
    if ml_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state is outside its table")) }
  }
  var sequences: List[Sequence] = []
  let total = code_bytes.len() * 8
  for index in range(count) {
    var ll_code = 0
    if ll_rle != null {
      ll_code = ll_rle
    } else if ll_table != null {
      ll_code = ll_table.entries[ll_state].symbol
    }
    var of_code = 0
    if of_rle != null {
      of_code = of_rle
    } else if of_table != null {
      of_code = of_table.entries[of_state].symbol
    }
    var ml_code = 0
    if ml_rle != null {
      ml_code = ml_rle
    } else if ml_table != null {
      ml_code = ml_table.entries[ml_state].symbol
    }
    if ll_code > MAX_LITERAL_CODE or ml_code > MAX_MATCH_CODE or of_code > MAX_OFFSET_CODE {
      return Err(failure.malformed(name, "a zstd sequence code is out of range"))
    }
    let ll_bits = format.LL_BITS[ll_code]
    let ml_bits = format.ML_BITS[ml_code]
    let of_read = back_take(code_bytes, bit_at, of_code)
    bit_at = of_read.position
    let ml_read = back_take(code_bytes, bit_at, ml_bits)
    bit_at = ml_read.position
    let ll_read = back_take(code_bytes, bit_at, ll_bits)
    bit_at = ll_read.position
    let offset = of_read.value + 1.word_shl(of_code)
    if offset == 0 { return Err(failure.malformed(name, "a zstd sequence has a zero offset")) }
    sequences += [Sequence(ll: format.LL_VALUES[ll_code] + ll_read.value, ml: format.ML_VALUES[ml_code] + ml_read.value, of: offset)]
    if index + 1 < count {
      if ll_rle == null and ll_table != null {
        let table = ll_table
        let entry = table.entries[ll_state]
        let read = back_take(code_bytes, bit_at, entry.bits)
        bit_at = read.position
        ll_state = entry.base + read.value
        if ll_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state leaves its table")) }
      }
      if ml_rle == null and ml_table != null {
        let table = ml_table
        let entry = table.entries[ml_state]
        let read = back_take(code_bytes, bit_at, entry.bits)
        bit_at = read.position
        ml_state = entry.base + read.value
        if ml_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state leaves its table")) }
      }
      if of_rle == null and of_table != null {
        let table = of_table
        let entry = table.entries[of_state]
        let read = back_take(code_bytes, bit_at, entry.bits)
        bit_at = read.position
        of_state = entry.base + read.value
        if of_state >= table.entries.len() { return Err(failure.malformed(name, "a zstd sequence state leaves its table")) }
      }
    }
    if total - bit_at < 0 { return Err(failure.malformed(name, "a zstd sequence stream is truncated")) }
  }
  if total - bit_at > 0 { return Err(failure.malformed(name, "a zstd sequence stream has extra bits")) }
  Ok(Sequences(sequences: sequences, ll: ll, of: of, ml: ml))
}

pure execute(name: Str, literals: List[Int], sequences: List[Sequence], output: List[Int], history: List[Int], frame_start: Int, window: Int, block_max: Int) -> Result[Executed, failure.LinkError> {
  var result = output
  var h0 = history[0]
  var h1 = history[1]
  var h2 = history[2]
  var literal_at = 0
  let block_start = result.len()
  for seq in sequences {
    if seq.ll > 0 {
      if literal_at + seq.ll > literals.len() {
        return Err(failure.malformed(name, "a zstd sequence copies literals that are not there"))
      }
      for index in range(seq.ll) {
        result += [literals[literal_at + index]]
      }
      literal_at += seq.ll
    }
    var actual = 0
    if seq.ll > 0 {
      if seq.of <= 3 {
        actual = if seq.of == 1 { h0 } else if seq.of == 2 { h1 } else { h2 }
      } else {
        actual = seq.of - 3
      }
    } else {
      if seq.of == 1 {
        actual = h1
      } else if seq.of == 2 {
        actual = h2
      } else if seq.of == 3 {
        actual = if h0 > 0 { h0 - 1 } else { 0 }
      } else {
        actual = seq.of - 3
      }
    }
    if seq.ll > 0 {
      if seq.of == 2 {
        h1 = h0
        h0 = actual
      } else if seq.of != 1 {
        h2 = h1
        h1 = h0
        h0 = actual
      }
    } else {
      if seq.of == 1 {
        h1 = h0
        h0 = actual
      } else {
        h2 = h1
        h1 = h0
        h0 = actual
      }
    }
    if actual <= 0 { return Err(failure.malformed(name, "a zstd sequence has a zero offset")) }
    let available = result.len() - frame_start
    if actual > available { return Err(failure.malformed(name, "a zstd match copies from before the frame")) }
    if actual > window { return Err(failure.malformed(name, "a zstd match copies from outside the window")) }
    if result.len() - block_start + seq.ml > block_max {
      return Err(failure.malformed(name, "a zstd block is larger than its limit"))
    }
    for _ in range(seq.ml) {
      result += [result[result.len() - actual]]
    }
  }
  if literal_at < literals.len() {
    let trailing = literals.len() - literal_at
    if result.len() - block_start + trailing > block_max {
      return Err(failure.malformed(name, "a zstd block is larger than its limit"))
    }
    for index in range(literal_at, literals.len()) {
      result += [literals[index]]
    }
  }
  Ok(Executed(output: result, history: [h0, h1, h2]))
}

## Decompresses the zstd code_bytes in data, which must yield exactly size bytes. `name` only labels failures.
export pure decode(name: Str, data: Bytes, size: Int) -> Result[Bytes, failure.LinkError] {
  if size < 0 { return Err(failure.malformed(name, "a compressed section has a negative size")) }
  if data.len() == 0 { return Err(failure.malformed(name, "a zstd stream is empty")) }
  var output: List[Int] = []
  var at = 0
  while at < data.len() {
    let magic = read_le(name, data, at, 4, "a zstd frame header")?
    if magic >= SKIPPABLE_LOW and magic <= SKIPPABLE_HIGH {
      let length = read_le(name, data, at + 4, 4, "a zstd skippable frame")?
      at += 8
      if length < 0 or length > data.len() - at {
        return Err(failure.malformed(name, "a zstd skippable frame is truncated"))
      }
      at += length
      continue
    }
    if magic != MAGIC { return Err(failure.malformed(name, "not a zstd frame")) }
    at += 4
    let descriptor = read_le(name, data, at, 1, "a zstd frame descriptor")?
    at += 1
    if descriptor.word_and(8) != 0 { return Err(failure.malformed(name, "a zstd frame uses a reserved flag")) }
    let fcs_flag = descriptor.word_shr(6).word_and(3)
    let single = descriptor.word_and(32) != 0
    let checksum = descriptor.word_and(4) != 0
    let dict_flag = descriptor.word_and(3)
    var window = 0
    if !single {
      let byte = read_le(name, data, at, 1, "a zstd window descriptor")?
      at += 1
      let exponent = byte.word_shr(3)
      let mantissa = byte.word_and(7)
      let base = 1.word_shl(10 + exponent)
      window = base + (base / 8) * mantissa
      if window < 1024 { return Err(failure.malformed(name, "a zstd window is too small")) }
    }
    let dict_length = if dict_flag == 0 { 0 } else if dict_flag == 1 { 1 } else if dict_flag == 2 { 2 } else { 4 }
    if dict_length > 0 {
      let dictionary = read_le(name, data, at, dict_length, "a zstd dictionary id")?
      at += dict_length
      if dictionary != 0 { return Err(failure.malformed(name, "a zstd frame needs a dictionary")) }
    }
    var frame_size: Int? = null
    let fcs_length = if fcs_flag == 0 { if single { 1 } else { 0 } } else if fcs_flag == 1 { 2 } else if fcs_flag == 2 { 4 } else { 8 }
    if fcs_length > 0 {
      let raw = read_le(name, data, at, fcs_length, "a zstd frame size")?
      at += fcs_length
      if fcs_length == 8 and raw < 0 { return Err(failure.malformed(name, "a zstd frame size is too big")) }
      let declared = if fcs_flag == 1 { raw + 256 } else { raw }
      if declared < 0 { return Err(failure.malformed(name, "a zstd frame size is negative")) }
      frame_size = declared
      if declared > size - output.len() {
        return Err(failure.malformed(name, "a zstd frame is larger than the section says"))
      }
    }
    if single { window = frame_size ?? 0 }
    let frame_start = output.len()
    var huff: HuffTable? = null
    var ll = empty_choice()
    var of = empty_choice()
    var ml = empty_choice()
    var history = [1, 4, 8]
    let block_max = if window < MAX_BLOCK_SIZE { window } else { MAX_BLOCK_SIZE }
    var last = false
    while !last {
      let raw_header = read_le(name, data, at, 3, "a zstd block header")?
      at += 3
      last = raw_header.word_and(1) == 1
      let kind = raw_header.word_shr(1).word_and(3)
      let length = raw_header.word_shr(3)
      if length > MAX_BLOCK_SIZE { return Err(failure.malformed(name, "a zstd block is larger than 128 KiB")) }
      if kind == 0 {
        if length > block_max { return Err(failure.malformed(name, "a zstd raw block is larger than its limit")) }
        if length > data.len() - at { return Err(failure.malformed(name, "a zstd raw block is truncated")) }
        let chunk = [(data.byte_at(at + index) ?? 0) for index in range(length)]
        output += chunk
        at += length
      } else if kind == 1 {
        if length > block_max { return Err(failure.malformed(name, "a zstd RLE block is larger than its limit")) }
        if at >= data.len() { return Err(failure.malformed(name, "a zstd RLE block is truncated")) }
        let byte = data.byte_at(at) ?? 0
        at += 1
        output += [byte for _ in range(length)]
      } else if kind == 2 {
        if length > data.len() - at { return Err(failure.malformed(name, "a zstd compressed block is truncated")) }
        let block = data.slice(at, length: length)
        at += length
        let scratch = Scratch(huff: huff, ll: ll, of: of, ml: ml, history: history)
        let literals = literals_section(name, block, scratch)?
        if literals.used > block.len() { return Err(failure.malformed(name, "a zstd literals section overruns its block")) }
        let rest = block.slice(literals.used, length: block.len() - literals.used)
        let parsed = sequences_section(name, rest, scratch)?
        if parsed.sequences.len() == 0 {
          if literals.literals.len() > block_max {
            return Err(failure.malformed(name, "a zstd block is larger than its limit"))
          }
          output += literals.literals
        } else {
          let ran = execute(name, literals.literals, parsed.sequences, output, history, frame_start, window, block_max)?
          output = ran.output
          history = ran.history
        }
        huff = literals.huff
        ll = parsed.ll
        of = parsed.of
        ml = parsed.ml
      } else {
        return Err(failure.malformed(name, "a zstd block has a reserved type"))
      }
      if output.len() > size { return Err(failure.malformed(name, "a zstd stream is longer than it says")) }
      if frame_size != null and output.len() - frame_start > frame_size {
        return Err(failure.malformed(name, "a zstd frame is longer than it says"))
      }
    }
    let frame_length = output.len() - frame_start
    if frame_size != null and frame_length != frame_size {
      return Err(failure.malformed(name, "a zstd frame is shorter than it says"))
    }
    if checksum {
      let expected = read_le(name, data, at, 4, "a zstd checksum")?
      at += 4
      match bytes.from_ints(output[frame_start..output.len()]) {
        Ok(frame) => {
          if xxh64.compute(frame).word_and(4294967295) != expected {
            return Err(failure.malformed(name, "a zstd frame fails its checksum"))
          }
        }
        Err(_) => return Err(failure.malformed(name, "a zstd frame did not decode")),
      }
    }
  }
  if output.len() != size { return Err(failure.malformed(name, "a zstd stream is shorter than it says")) }
  match bytes.from_ints(output) {
    Ok(result) => Ok(result)
    Err(_) => Err(failure.malformed(name, "a zstd stream did not decode"))
  }
}
