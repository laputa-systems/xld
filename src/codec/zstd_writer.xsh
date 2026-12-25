##! Writes zstd frames (RFC 8878) for compressed debug sections.
##!
##! A run of one byte becomes an RLE block. Other blocks are compressed with a hash-chain match
##! finder, Huffman-coded literals and sequences over the predefined FSE tables, or kept raw
##! when compression does not make the block smaller.

use src.codec.zstd_format as format
use src.contracts.failure

const BLOCK_SIZE = 65536
const COMPRESS_BLOCK = 1023
const MAGIC = [40, 181, 47, 253]
const HASH_SIZE = 4096
const MOST_MATCH = 258
const MAX_WEIGHTS = 16

type Sequence = {ll: Int, ml: Int, offset: Int}
type Matched = {literals: List[Int], sequences: List[Sequence]}
type Huffman = {lens: List[Int], codes: List[Int], weights: List[Int]}
type EncState = {index: Int, base: Int, last: Int, bits: Int}
type FseEnc = {states: List[List[EncState]]}
type Encoded = {ok: Bool, bytes: List[Int]}
type Code = {code: Int, add: Int, bits: Int}
type Weights = {probs: List[Int], log: Int}

pure little(value: Int, width: Int) -> List[Int] {
  [value.word_shr(index * 8).word_and(255) for index in range(width)]
}

pure frame_header(size: Int) -> List[Int] {
  # Single_Segment_flag is set, so the frame carries the content size and no window descriptor.
  if size < 256 {
    [32] + little(size, 1)
  } else if size <= 65791 {
    [96] + little(size - 256, 2)
  } else if size <= 4294967295 {
    [160] + little(size, 4)
  } else {
    [224] + little(size, 8)
  }
}

pure distribute_weights(amount: Int) -> List[Int] {
  var weights = [1, 1]
  var target = 1
  var counter = 2
  while weights.len() < amount {
    var added = 1.word_shl(counter - target)
    let space = amount - weights.len()
    if added > space {
      target = counter
      added = 1
    }
    for _ in range(added) { weights += [target] }
    counter += 1
  }
  weights
}

pure redistribute_weights(initial: List[Int], max_bits: Int) -> List[Int] {
  var weights = initial
  var total = 0
  for weight in weights { total += 1.word_shl(weight) }
  let sum_log = format.bit_length(total) - 1
  if sum_log < max_bits { return weights }
  let decrease = sum_log - max_bits + 1
  var added = 0
  for index in range(weights.len()) {
    if weights[index] < decrease {
      for add in range(weights[index], decrease) { added += 1.word_shl(add) }
      weights[index] = decrease
    }
  }
  while added > 0 {
    var at = 0
    var weight = 0
    for index, current in weights {
      if 1.word_shl(current - 1) > added { break }
      if current > weight {
        weight = current
        at = index
      }
    }
    added -= 1.word_shl(weight - 1)
    weights[at] = weights[at] - 1
  }
  if weights[0] > 1 {
    let offset = weights[0] - 1
    for index in range(weights.len()) { weights[index] = weights[index] - offset }
  }
  weights
}

pure huffman_for(literals: List[Int]) -> Huffman {
  var maximum = 0
  for symbol in literals {
    if symbol > maximum { maximum = symbol }
  }
  var counts = [0 for _ in range(maximum + 1)]
  for symbol in literals { counts[symbol] += 1 }
  var present = 0
  for count in counts {
    if count > 0 { present += 1 }
  }
  let distributed = distribute_weights(present)
  let limit = format.bit_length(distributed.len()) - 1 + 2
  let weights = redistribute_weights(distributed, limit)
  var order: List[Int] = []
  for symbol in range(counts.len()) {
    if counts[symbol] > 0 { order += [symbol] }
  }
  var first = 1
  while first < order.len() {
    let symbol = order[first]
    var back = first - 1
    while back >= 0 and counts[order[back]] > counts[symbol] {
      order[back + 1] = order[back]
      back -= 1
    }
    order[back + 1] = symbol
    first += 1
  }
  var wdisp = [0 for _ in range(counts.len())]
  for index, symbol in order { wdisp[symbol] = weights[index] }
  var entries: List[Int] = [symbol for symbol in range(wdisp.len()) if wdisp[symbol] > 0]
  var second = 1
  while second < entries.len() {
    let symbol = entries[second]
    var back = second - 1
    while back >= 0 and wdisp[entries[back]] > wdisp[symbol] {
      entries[back + 1] = entries[back]
      back -= 1
    }
    entries[back + 1] = symbol
    second += 1
  }
  var total = 0
  for symbol in entries { total += 1.word_shl(wdisp[symbol] - 1) }
  let max_bits = format.bit_length(total) - 1
  var codes = [0 for _ in range(counts.len())]
  var lens = [0 for _ in range(counts.len())]
  var code = 0
  var weight = 0
  var width = 0
  for symbol in entries {
    let next = wdisp[symbol]
    if next != weight {
      code = code.word_shr(next - weight)
      width = max_bits - next + 1
      weight = next
    }
    codes[symbol] = code
    lens[symbol] = width
    code += 1
  }
  var longest = 0
  for width_now in lens {
    if width_now > longest { longest = width_now }
  }
  let table_weights = [if lens[symbol] > 0 { longest + 1 - lens[symbol] } else { 0 } for symbol in range(lens.len())]
  Huffman(lens: lens, codes: codes, weights: table_weights)
}

pure encode_literals_header(kind: Int, size: Int) -> List[Int] {
  [kind + 12 + (size.word_and(15)).word_shl(4), size.word_shr(4).word_and(255), size.word_shr(12).word_and(255)]
}

pure huffman_literals_header(regenerated: Int, compressed: Int) -> List[Int] {
  [2 + (regenerated.word_and(15)).word_shl(4), regenerated.word_shr(4).word_and(63) + (compressed.word_and(3)).word_shl(6), compressed.word_shr(2).word_and(255)]
}

pure encode_huff_stream(literals: List[Int], huff: Huffman) -> List[Int] {
  var out: List[Int] = []
  var acc = 0
  var bits = 0
  var index = literals.len() - 1
  while index >= 0 {
    let symbol = literals[index]
    let width = huff.lens[symbol]
    if width > 0 {
      acc = acc.word_or(huff.codes[symbol].word_shl(bits))
      bits += width
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
    }
    index -= 1
  }
  let fill = if bits == 0 { 8 } else { 8 - bits }
  acc = acc.word_or(1.word_shl(bits))
  bits += fill
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  out
}

pure encode_fse_table(probs: List[Int], log: Int) -> List[Int] {
  var out: List[Int] = []
  var acc = 0
  var bits = 0
  acc = acc.word_or((log - 5).word_shl(bits))
  bits += 4
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  var counter = 0
  let total = 1.word_shl(log)
  var index = 0
  while counter < total {
    let remaining = total - counter + 1
    let width = format.bit_length(remaining)
    let low = (1.word_shl(width) - 1) - remaining
    let mask = 1.word_shl(width - 1) - 1
    let prob = probs[index]
    index += 1
    let value = prob + 1
    if value < low {
      let count = width - 1
      acc = acc.word_or(value.word_and(1.word_shl(count) - 1).word_shl(bits))
      bits += count
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
    } else if value > mask {
      let stored = value + low
      acc = acc.word_or(stored.word_and(1.word_shl(width) - 1).word_shl(bits))
      bits += width
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
    } else {
      acc = acc.word_or(value.word_and(1.word_shl(width) - 1).word_shl(bits))
      bits += width
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
    }
    if prob == -1 {
      counter += 1
    } else if prob > 0 {
      counter += prob
    } else {
      var zeros = 0
      while probs[index] == 0 {
        zeros += 1
        index += 1
        if zeros == 3 {
          acc = acc.word_or(3.word_shl(bits))
          bits += 2
          while bits >= 8 {
            out += [acc.word_and(255)]
            acc = acc.word_shr(8)
            bits -= 8
          }
          zeros = 0
        }
      }
      acc = acc.word_or(zeros.word_shl(bits))
      bits += 2
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
    }
  }
  if bits > 0 { out += [acc.word_and(255)] }
  out
}

pure build_weights(counts: List[Int], max_log: Int) -> Weights {
  var probs = counts
  var lowest = 0
  for count in probs {
    if count > 0 and (count < lowest or lowest == 0) { lowest = count }
  }
  lowest -= 1
  var highest = 0
  for index in range(probs.len()) {
    if probs[index] > 0 { probs[index] = probs[index] - lowest }
    if probs[index] > highest { highest = probs[index] }
  }
  if highest > 0 and highest > probs.len() {
    let divisor = highest / probs.len()
    for index in range(probs.len()) {
      if probs[index] > 0 {
        let scaled = probs[index] / divisor
        probs[index] = if scaled < 1 { 1 } else { scaled }
      }
    }
  }
  var total = 0
  for count in probs { total += count }
  var log = format.bit_length(total)
  if log < 5 { log = 5 }
  if log > max_log { log = max_log }
  let target = 1.word_shl(log)
  if total < target {
    var top = 0
    for index in range(probs.len()) {
      if probs[index] > probs[top] { top = index }
    }
    probs[top] = probs[top] + (target - total)
  } else {
    var excess = total - target
    while excess > 0 {
      var at = 0
      var smallest = 0
      for index in range(probs.len()) {
        if probs[index] > 1 and (smallest == 0 or probs[index] < smallest) {
          smallest = probs[index]
          at = index
        }
      }
      if smallest == 0 { excess = 0 } else {
        var cut = smallest - 1
        if cut > excess { cut = excess }
        probs[at] = probs[at] - cut
        excess -= cut
      }
    }
  }
  var top = 0
  for index in range(probs.len()) {
    if probs[index] > probs[top] { top = index }
  }
  let half = 1.word_shl(log - 1)
  if probs.len() > 1 and probs[top] > half {
    let moved = probs[top] - half
    probs[top] = probs[top] - moved
    let reduced = probs[top]
    var second = 0
    for prob in probs {
      if prob != reduced and prob > second { second = prob }
    }
    var at = 0
    var found = false
    for index in range(probs.len()) {
      if !found and probs[index] == second {
        at = index
        found = true
      }
    }
    if found { probs[at] = probs[at] + moved }
  }
  Weights(probs: probs, log: log)
}

pure build_encoder(probs: List[Int], log: Int) -> FseEnc {
  let entries = format.fse_entries(log, probs)
  var states: List[List[EncState]] = [[] for _ in range(probs.len())]
  for index, entry in entries {
    let state = EncState(index: index, base: entry.base, last: entry.base + 1.word_shl(entry.bits) - 1, bits: entry.bits)
    states[entry.symbol] = states[entry.symbol] + [state]
  }
  FseEnc(states: states)
}

pure state_for(encoder: FseEnc, symbol: Int, target: Int) -> EncState {
  for state in encoder.states[symbol] {
    if target >= state.base and target <= state.last { return state }
  }
  EncState(index: 0, base: 0, last: 0, bits: 0)
}

pure encode_weights_stream(data: List[Int], weights: Weights) -> List[Int] {
  let encoder = build_encoder(weights.probs, weights.log)
  var out: List[Int] = []
  var acc = 0
  var bits = 0
  var count = data.len()
  var first = encoder.states[data[count - 1]][0]
  var second = encoder.states[data[count - 2]][0]
  var index = count - 4
  var running = true
  while running {
    let next_first = state_for(encoder, data[index + 1], first.index)
    let first_bits = next_first.bits
    acc = acc.word_or((first.index - next_first.base).word_and(1.word_shl(first_bits) - 1).word_shl(bits))
    bits += first_bits
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
    first = next_first
    let next_second = state_for(encoder, data[index], second.index)
    let second_bits = next_second.bits
    acc = acc.word_or((second.index - next_second.base).word_and(1.word_shl(second_bits) - 1).word_shl(bits))
    bits += second_bits
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
    second = next_second
    if index < 2 { running = false } else { index -= 2 }
  }
  if index == 1 {
    let next_first = state_for(encoder, data[0], first.index)
    let first_bits = next_first.bits
    acc = acc.word_or((first.index - next_first.base).word_and(1.word_shl(first_bits) - 1).word_shl(bits))
    bits += first_bits
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
    first = next_first
    acc = acc.word_or(second.index.word_and(1.word_shl(weights.log) - 1).word_shl(bits))
    bits += weights.log
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
    acc = acc.word_or(first.index.word_and(1.word_shl(weights.log) - 1).word_shl(bits))
    bits += weights.log
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
  } else {
    acc = acc.word_or(first.index.word_and(1.word_shl(weights.log) - 1).word_shl(bits))
    bits += weights.log
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
    acc = acc.word_or(second.index.word_and(1.word_shl(weights.log) - 1).word_shl(bits))
    bits += weights.log
    while bits >= 8 {
      out += [acc.word_and(255)]
      acc = acc.word_shr(8)
      bits -= 8
    }
  }
  let fill = if bits == 0 { 8 } else { 8 - bits }
  acc = acc.word_or(1.word_shl(bits))
  bits += fill
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  out
}

pure encode_huffman_table(weights: List[Int]) -> Encoded {
  if weights.len() <= MAX_WEIGHTS {
    var out = [weights.len() + 127]
    var index = 0
    while index + 1 < weights.len() {
      out += [weights[index + 1].word_and(15) + weights[index].word_and(15).word_shl(4)]
      index += 2
    }
    if index < weights.len() { out += [weights[index].word_and(15).word_shl(4)] }
    return Encoded(ok: true, bytes: out)
  }
  var highest = 0
  for weight in weights {
    if weight > highest { highest = weight }
  }
  var counts = [0 for _ in range(highest + 1)]
  for weight in weights { counts[weight] += 1 }
  let built = build_weights(counts, 6)
  let table = encode_fse_table(built.probs, built.log)
  let encoded_stream = encode_weights_stream(weights, built)
  let total = table.len() + encoded_stream.len()
  if total >= 128 { return Encoded(ok: false, bytes: []) }
  Encoded(ok: true, bytes: [total] + table + encoded_stream)
}

pure encode_literals(literals: List[Int]) -> List[Int] {
  let count = literals.len()
  let raw = encode_literals_header(0, count) + literals
  if count == 0 { return raw }
  let first = literals[0]
  var same = true
  for symbol in literals {
    if symbol != first {
      same = false
      break
    }
  }
  if same { return encode_literals_header(1, count) + [first] }
  let huff = huffman_for(literals)
  let table_weights = huff.weights[0..huff.weights.len() - 1]
  let tree = encode_huffman_table(table_weights)
  if !tree.ok { return raw }
  let encoded_stream = encode_huff_stream(literals, huff)
  let compressed = tree.bytes.len() + encoded_stream.len()
  if count > 1023 or compressed > 1023 { return raw }
  let section = huffman_literals_header(count, compressed) + tree.bytes + encoded_stream
  if section.len() < raw.len() { section } else { raw }
}

pure encode_literal_length(value: Int) -> Code {
  var code = 0
  while code < 35 and value >= format.LL_VALUES[code] + 1.word_shl(format.LL_BITS[code]) {
    code += 1
  }
  Code(code: code, add: value - format.LL_VALUES[code], bits: format.LL_BITS[code])
}

pure encode_match_length(value: Int) -> Code {
  var code = 0
  while code < 52 and value >= format.ML_VALUES[code] + 1.word_shl(format.ML_BITS[code]) {
    code += 1
  }
  Code(code: code, add: value - format.ML_VALUES[code], bits: format.ML_BITS[code])
}

pure encode_offset(value: Int) -> Code {
  let code = format.bit_length(value) - 1
  Code(code: code, add: value - 1.word_shl(code), bits: code)
}

pure encode_sequences(sequences: List[Sequence]) -> List[Int] {
  let count = sequences.len()
  if count == 0 { return [0] }
  var out: List[Int] = []
  if count <= 127 {
    out += [count]
  } else if count <= 32767 {
    out += [(count.word_shr(8)).word_or(128), count.word_and(255)]
  } else {
    let encoded = count - 32512
    out += [255, encoded.word_shr(8).word_and(255), encoded.word_and(255)]
  }
  out += [0]
  let ll_table = build_encoder(format.LL_DEFAULT, 6)
  let ml_table = build_encoder(format.ML_DEFAULT, 6)
  let of_table = build_encoder(format.OF_DEFAULT, 5)
  let last = sequences[count - 1]
  let ll_last = encode_literal_length(last.ll)
  let ml_last = encode_match_length(last.ml)
  let of_last = encode_offset(last.offset + 3)
  var ll_state = ll_table.states[ll_last.code][0]
  var ml_state = ml_table.states[ml_last.code][0]
  var of_state = of_table.states[of_last.code][0]
  var acc = 0
  var bits = 0
  acc = acc.word_or(ll_last.add.word_shl(bits))
  bits += ll_last.bits
  acc = acc.word_or(ml_last.add.word_shl(bits))
  bits += ml_last.bits
  acc = acc.word_or(of_last.add.word_shl(bits))
  bits += of_last.bits
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  if count > 1 {
    var index = count - 2
    while index >= 0 {
      let sequence = sequences[index]
      let ll = encode_literal_length(sequence.ll)
      let ml = encode_match_length(sequence.ml)
      let of = encode_offset(sequence.offset + 3)
      let next_of = state_for(of_table, of.code, of_state.index)
      acc = acc.word_or((of_state.index - next_of.base).word_and(1.word_shl(next_of.bits) - 1).word_shl(bits))
      bits += next_of.bits
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
      of_state = next_of
      let next_ml = state_for(ml_table, ml.code, ml_state.index)
      acc = acc.word_or((ml_state.index - next_ml.base).word_and(1.word_shl(next_ml.bits) - 1).word_shl(bits))
      bits += next_ml.bits
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
      ml_state = next_ml
      let next_ll = state_for(ll_table, ll.code, ll_state.index)
      acc = acc.word_or((ll_state.index - next_ll.base).word_and(1.word_shl(next_ll.bits) - 1).word_shl(bits))
      bits += next_ll.bits
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
      ll_state = next_ll
      acc = acc.word_or(ll.add.word_shl(bits))
      bits += ll.bits
      acc = acc.word_or(ml.add.word_shl(bits))
      bits += ml.bits
      acc = acc.word_or(of.add.word_shl(bits))
      bits += of.bits
      while bits >= 8 {
        out += [acc.word_and(255)]
        acc = acc.word_shr(8)
        bits -= 8
      }
      index -= 1
    }
  }
  acc = acc.word_or(ml_state.index.word_shl(bits))
  bits += 6
  acc = acc.word_or(of_state.index.word_shl(bits))
  bits += 5
  acc = acc.word_or(ll_state.index.word_shl(bits))
  bits += 6
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  let fill = if bits == 0 { 8 } else { 8 - bits }
  acc = acc.word_or(1.word_shl(bits))
  bits += fill
  while bits >= 8 {
    out += [acc.word_and(255)]
    acc = acc.word_shr(8)
    bits -= 8
  }
  out
}

pure match_data(data: Bytes) -> Matched {
  let count = data.len()
  var head = [-1 for _ in range(HASH_SIZE)]
  var previous = [-1 for _ in range(count)]
  var literals: List[Int] = []
  var sequences: List[Sequence] = []
  var position = 0
  var literal_start = 0
  while position < count {
    var best_length = 0
    var best_offset = 0
    if position + 2 < count {
      let b0 = data.byte_at(position) ?? 0
      let b1 = data.byte_at(position + 1) ?? 0
      let b2 = data.byte_at(position + 2) ?? 0
      let hash = ((b0 * 31 + b1) * 31 + b2).word_and(HASH_SIZE - 1)
      var candidate = head[hash]
      previous[position] = candidate
      head[hash] = position
      let limit = if count - position < MOST_MATCH { count - position } else { MOST_MATCH }
      var steps = 0
      while candidate >= 0 and steps < 32 {
        var length = 0
        while length < limit and (data.byte_at(candidate + length) ?? 0) == (data.byte_at(position + length) ?? 0) {
          length += 1
        }
        if length > best_length {
          best_length = length
          best_offset = position - candidate
          if length == limit { break }
        }
        candidate = previous[candidate]
        steps += 1
      }
    }
    if best_length >= 3 {
      let ll = position - literal_start
      for index in range(literal_start, position) { literals += [data.byte_at(index) ?? 0] }
      sequences += [Sequence(ll: ll, ml: best_length, offset: best_offset)]
      var inside = 1
      while inside < best_length {
        let at = position + inside
        if at + 2 < count {
          let x0 = data.byte_at(at) ?? 0
          let x1 = data.byte_at(at + 1) ?? 0
          let x2 = data.byte_at(at + 2) ?? 0
          let hash = ((x0 * 31 + x1) * 31 + x2).word_and(HASH_SIZE - 1)
          previous[at] = head[hash]
          head[hash] = at
        }
        inside += 1
      }
      position += best_length
      literal_start = position
    } else {
      position += 1
    }
  }
  for index in range(literal_start, count) { literals += [data.byte_at(index) ?? 0] }
  Matched(literals: literals, sequences: sequences)
}

pure compress_block(data: Bytes) -> List[Int] {
  let matched = match_data(data)
  let literals = encode_literals(matched.literals)
  let sequences = encode_sequences(matched.sequences)
  literals + sequences
}

## Compresses data into one zstd frame. level is accepted for the command line's levels; blocks
## are compressed the same way at every level.
export pure compress(level: Int, data: Bytes) -> Result[Bytes, failure.LinkError] {
  let n = data.len()
  var out: List[Int] = []
  out += MAGIC
  out += frame_header(n)
  if n == 0 {
    out += little(1, 3)
  } else {
    var position = 0
    while position < n {
      let remaining = n - position
      let outer = if remaining > BLOCK_SIZE { BLOCK_SIZE } else { remaining }
      let first = data.byte_at(position) ?? 0
      var same_outer = true
      var check = 1
      while check < outer {
        if (data.byte_at(position + check) ?? 0) != first {
          same_outer = false
          break
        }
        check += 1
      }
      if same_outer {
        let last = position + outer >= n
        let header = (if last { 1 } else { 0 }) + 2 + outer.word_shl(3)
        out += little(header, 3)
        out += [first]
        position += outer
        continue
      }
      var inside = 0
      while inside < outer {
        let left = outer - inside
        let length = if left > COMPRESS_BLOCK { COMPRESS_BLOCK } else { left }
        let start = position + inside
        let last = start + length >= n
        let head = data.byte_at(start) ?? 0
        var same = true
        var walk = 1
        while walk < length {
          if (data.byte_at(start + walk) ?? 0) != head {
            same = false
            break
          }
          walk += 1
        }
        if same {
          let header = (if last { 1 } else { 0 }) + 2 + length.word_shl(3)
          out += little(header, 3)
          out += [head]
        } else if length >= 8 {
          let chunk = data.slice(start, length: length)
          let body = compress_block(chunk)
          if body.len() < length {
            let header = (if last { 1 } else { 0 }) + 4 + body.len().word_shl(3)
            out += little(header, 3)
            out += body
          } else {
            let header = (if last { 1 } else { 0 }) + length.word_shl(3)
            out += little(header, 3)
            for index in range(length) { out += [data.byte_at(start + index) ?? 0] }
          }
        } else {
          let header = (if last { 1 } else { 0 }) + length.word_shl(3)
          out += little(header, 3)
          for index in range(length) { out += [data.byte_at(start + index) ?? 0] }
        }
        inside += length
      }
      position += outer
    }
  }
  match bytes.from_ints(out) {
    Ok(result) => Ok(result)
    Err(_) => Err(failure.LinkError.Limit(limit: "output_bytes", message: "the compressed encoded_stream does not fit in bytes"))
  }
}
