##! Tables shared by the zstd reader and writer (RFC 8878): literal and match length codes,
##! the predefined FSE distributions and an FSE decoding table.

use src.contracts.failure

## Literal length code values (RFC 8878 Appendix A).
export const LL_VALUES = [
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40,
  48, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536,
]
## Extra bits after each literal length code.
export const LL_BITS = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3,
  4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
]
## Match length code values.
export const ML_VALUES = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26,
  27, 28, 29, 30, 31, 32, 33, 34, 35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
  4099, 8195, 16387, 32771, 65539,
]
## Extra bits after each match length code.
export const ML_BITS = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
  12, 13, 14, 15, 16,
]
## Predefined literal length FSE distribution, accuracy log 6.
export const LL_DEFAULT = [
  4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2,
  2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1,
]
## Predefined match length FSE distribution, accuracy log 6.
export const ML_DEFAULT = [
  1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
  -1, -1, -1, -1, -1,
]
## Predefined offset FSE distribution, accuracy log 5.
export const OF_DEFAULT = [
  1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  -1, -1, -1, -1, -1,
]

## The base and extra width of an FSE state range.
export type Shape = {base: Int, bits: Int}

## The number of bits needed to write value, zero for zero.
export pure bit_length(value: Int) -> Int {
  var count = 0
  var rest = value
  while rest > 0 {
    count += 1
    rest = rest / 2
  }
  count
}

## One FSE table entry: the symbol, the bits read to reach the next state, and that state's base.
export type FseEntry = {symbol: Int, bits: Int, base: Int}

pure fse_next(position: Int, size: Int) -> Int {
  (position + size / 2 + size / 8 + 3).word_and(size - 1)
}

pure fse_shape(total: Int, states: Int, number: Int) -> Shape {
  let top = bit_length(states)
  let slices = if 1.word_shl(top - 1) == states { states } else { 1.word_shl(top) }
  let doubled = slices - states
  let single = states - doubled
  let width = total / slices
  let bits = bit_length(width) - 1
  if number < doubled {
    Shape(base: single * width + number * width * 2, bits: bits + 1)
  } else {
    Shape(base: (number - doubled) * width, bits: bits)
  }
}

## Builds the FSE decoding table for valid probabilities normalized to 1 << log.
export pure fse_entries(log: Int, probabilities: List[Int]) -> List[FseEntry] {
  let size = 1.word_shl(log)
  var entries = [FseEntry(symbol: 0, bits: 0, base: 0) for _ in range(size)]
  var negative = size
  for symbol, probability in probabilities {
    if probability == -1 {
      negative -= 1
      entries[negative] = FseEntry(symbol: symbol, bits: log, base: 0)
    }
  }
  var position = 0
  for symbol, probability in probabilities {
    var placed = 0
    while placed < probability {
      entries[position] = FseEntry(symbol: symbol, bits: 0, base: 0)
      position = fse_next(position, size)
      while position >= negative {
        position = fse_next(position, size)
      }
      placed += 1
    }
  }
  var counts = [0 for _ in range(probabilities.len())]
  for index in range(negative) {
    let entry = entries[index]
    let probability = probabilities[entry.symbol]
    let count = counts[entry.symbol]
    let shape = fse_shape(size, probability, count)
    entries[index] = FseEntry(symbol: entry.symbol, bits: shape.bits, base: shape.base)
    counts[entry.symbol] = count + 1
  }
  entries
}

## Builds the FSE decoding table for probabilities normalized to 1 << log, rejecting a broken table.
export pure fse_build(name: Str, log: Int, probabilities: List[Int], max_symbol: Int) -> Result[List[FseEntry], failure.LinkError] {
  if log <= 0 or log > 9 { return Err(failure.malformed(name, "a zstd table has an invalid accuracy log")) }
  if probabilities.len() > max_symbol + 1 { return Err(failure.malformed(name, "a zstd table has too many symbols")) }
  Ok(fse_entries(log, probabilities))
}

