##! Code-quality parity kernels for the native-execution experiment: small pure functions with the
##! shapes of xld's hottest interpreted functions (a binary search over a dense Int list like
##! layout/merge.locate, Adler-32 over Bytes like codec/adler32.compute, a 64-bit xorshift word mix
##! like debug/words, an Int-list sum loop, a bounds-checked little-endian u64 field reader like
##! elf/fields.u64, and a sorted merge/compaction loop like layout/merge). They are compiled with
##! `native-lex package` and run next to the Rust implementation in parity.rs with the same
##! algorithm and inputs.
##! Usage: kernels.xsh -- <search|adler|wordmix|listsum|elfread|merge> [COUNT]

pure locate(starts: List[Int], size: Int, value: Int) -> Int {
  if value < 0 or value >= size { return -1 }
  var low = 0
  var high = starts.len()
  while high - low > 1 {
    let middle = (low + high) / 2
    if starts[middle] <= value { low = middle } else { high = middle }
  }
  low
}

pure search(starts: List[Int], count: Int) -> Int {
  var total = 0
  var n = 0
  while n < count {
    total += locate(starts, 4096, (n * 37) % 4096)
    n += 1
  }
  total
}

const MODULUS = 65521
const NMAX = 5552

pure adler(data: Bytes) -> Int {
  var low = 1
  var high = 0
  var since = 0
  for byte in data {
    low += byte
    high += low
    since += 1
    if since == NMAX {
      low = low % MODULUS
      high = high % MODULUS
      since = 0
    }
  }
  low = low % MODULUS
  high = high % MODULUS
  high * 65536 + low
}

pure adler_loop(data: Bytes, count: Int) -> Int {
  var total = 0
  var n = 0
  while n < count {
    total += adler(data)
    n += 1
  }
  total
}

pure wordmix(seed: Int, count: Int) -> Int {
  var x = seed
  var n = 0
  while n < count {
    x = x.word_xor(x.word_shl(13))
    x = x.word_xor(x.word_shr(7))
    x = x.word_xor(x.word_shl(17))
    n += 1
  }
  x
}

pure listsum(values: List[Int], count: Int) -> Int {
  var total = 0
  var n = 0
  while n < count {
    var i = 0
    while i < values.len() {
      total += values[i] * 3 - i
      i += 1
    }
    n += 1
  }
  total
}

pure u64(data: Bytes, at: Int) -> Int {
  if at < 0 or at >= data.len() or data.len() - at < 8 { -1 } else { bytes.read_le(data, 8, at) ?? 0 }
}

pure elfread(data: Bytes, count: Int) -> Int {
  var total = 0
  var n = 0
  let span = data.len() - 8
  while n < count {
    let at = (n * 37) % span
    total += u64(data, at).word_and(65535)
    n += 1
  }
  total
}

pure merge(a: List[Int], b: List[Int], count: Int) -> Int {
  var total = 0
  var n = 0
  while n < count {
    var i = 0
    var j = 0
    var last = -1
    while i < a.len() or j < b.len() {
      var value = 0
      if j >= b.len() or (i < a.len() and a[i] <= b[j]) {
        value = a[i]
        i += 1
      } else {
        value = b[j]
        j += 1
      }
      if value != last {
        total += value
        last = value
      }
    }
    n += 1
  }
  total
}

proc main() {
  let kernel = if args.len() > 0 { args[0] } else { "search" }
  let count = if args.len() > 1 { args[1] as Int } else { 1 }
  if kernel == "search" {
    var starts: List[Int] = []
    var i = 0
    while i < 256 {
      starts += [i * 16]
      i += 1
    }
    print f"{search(starts, count)}"
  } else if kernel == "adler" {
    let data = bytes.from_ints([(i * 31 + 7) % 251 for i in range(65536)]) ?? b""
    print f"{adler_loop(data, count)}"
  } else if kernel == "wordmix" {
    print f"{wordmix(2685821657736338717, count)}"
  } else if kernel == "listsum" {
    var values: List[Int] = []
    var i = 0
    while i < 256 {
      values += [i * 16]
      i += 1
    }
    print f"{listsum(values, count)}"
  } else if kernel == "elfread" {
    let data = bytes.from_ints([(i * 31 + 7) % 251 for i in range(65536)]) ?? b""
    print f"{elfread(data, count)}"
  } else if kernel == "merge" {
    var a: List[Int] = []
    var b: List[Int] = []
    var i = 0
    while i < 256 {
      a += [i * 16]
      b += [i * 16 + 8]
      i += 1
    }
    print f"{merge(a, b, count)}"
  } else {
    fail f"unknown kernel: {kernel}"
  }
}

main()
