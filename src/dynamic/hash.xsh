##! The two symbol hash tables of a dynamic output: SysV `.hash` and `.gnu.hash`.
##! Layouts follow the donor's `.hash` and `.gnu.hash` chunks (MIT, mold).

use src.contracts.failure
use src.elf.names as elfn

const MASK32 = 4294967295
const LOAD_FACTOR = 8
const BLOOM_SHIFT = 26

pure sysv_hash(name: Str) -> Int {
  var h = 0
  for c in elfn.encode(name) {
    h = (h * 16 + c).word_and(MASK32)
    let g = h.word_and(4026531840)
    if g != 0 { h = h.word_xor(g.word_shr(24)) }
    h = h.word_and(268435455)
  }
  h
}

pure gnu_hash(name: Str) -> Int {
  var h = 5381
  for c in elfn.encode(name) {
    h = (h * 33 + c).word_and(MASK32)
  }
  h
}

pure fits(what: Str, value: Int) -> Result[Int, failure.LinkError] {
  if value < 0 or value > MASK32 {
    Err(failure.LinkError.Limit(limit: what, message: f"{what} does not fit in 32 bits"))
  } else {
    Ok(value)
  }
}

pure word(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(b) => b
    Err(_) => b""
  }
}

## The SysV hash of a name, as a loader computes it.
export pure sysv_of(name: Str) -> Int { sysv_hash(name) }

## The GNU hash of a name.
export pure gnu_of(name: Str) -> Int { gnu_hash(name) }

## Builds `.hash` for names in dynamic symbol table order; index 0 is the null symbol. Entries are 32-bit.
export pure sysv(names: List[Str]) -> Result[Bytes, failure.LinkError] {
  let n = names.len()
  let _ = fits("dynamic symbol count", n)?
  var buckets: List[Int] = []
  var chains: List[Int] = []
  for _ in range(n) {
    buckets += [0]
    chains += [0]
  }
  for i in range(n) {
    if i == 0 { continue }
    let slot = sysv_hash(names[i]) % n
    chains[i] = buckets[slot]
    buckets[slot] = i
  }
  var parts = [word(n), word(n)]
  for v in buckets { parts += [word(v)] }
  for v in chains { parts += [word(v)] }
  Ok(bytes.concat(parts))
}

pure bucket_count(n: Int) -> Int { n / LOAD_FACTOR + 1 }

type Keyed = {index: Int, bucket: Int, name: Str}

## The GNU hash order and each name's hash, in input order.
export type GnuOrder = {order: List[Int], hashes: List[Int]}

## The order GNU hash requires for exported names: by bucket, then name, then input position, with each name's hash.
export pure gnu_order_hashes(names: List[Str]) -> GnuOrder {
  let buckets = bucket_count(names.len())
  var keyed: List[Keyed] = []
  var hashes: List[Int] = []
  for i, name in names {
    let h = gnu_hash(name)
    hashes += [h]
    keyed += [Keyed(index: i, bucket: h % buckets, name: name)]
  }
  let by_name = keyed |> sort-by .name
  let by_bucket = by_name |> sort-by .bucket
  GnuOrder(order: [item.index for item in by_bucket], hashes: hashes)
}

## The order GNU hash requires for exported names: by bucket, then name, then input position.
## Returns the input indices in output order.
export pure gnu_order(names: List[Str]) -> List[Int] {
  gnu_order_hashes(names).order
}

## Builds `.gnu.hash` for exported names already in gnu_order, given each name's hash. first_index is the dynamic symbol
## index of names[0].
export pure gnu_hashed(hashes: List[Int], first_index: Int) -> Result[Bytes, failure.LinkError] {
  let n = hashes.len()
  let _ = fits("dynamic symbol index", first_index)?
  let _ = fits("dynamic symbol index", first_index + n)?
  let buckets = bucket_count(n)
  var bloom_count = 1
  while bloom_count < n * 12 / 64 { bloom_count *= 2 }
  var lo: List[Int] = []
  var hi: List[Int] = []
  for _ in range(bloom_count) {
    lo += [0]
    hi += [0]
  }
  var heads: List[Int] = []
  for _ in range(buckets) { heads += [0] }
  var slots: List[Int] = []
  for h in hashes {
    slots += [h % buckets]
    let w = (h / 64) % bloom_count
    for bit in [h % 64, h.word_shr(BLOOM_SHIFT) % 64] {
      if bit < 32 {
        lo[w] = lo[w].word_or(1.word_shl(bit))
      } else {
        hi[w] = hi[w].word_or(1.word_shl(bit - 32))
      }
    }
  }
  # A bucket starts at its first symbol, so the first of each chain is written last.
  for k in range(n) {
    let i = n - 1 - k
    heads[slots[i]] = first_index + i
  }
  var parts = [word(buckets), word(first_index), word(bloom_count), word(BLOOM_SHIFT)]
  for w in range(bloom_count) { parts += [word(lo[w]), word(hi[w])] }
  for v in heads { parts += [word(v)] }
  for i in range(n) {
    let last = i + 1 == n or slots[i] != slots[i + 1]
    parts += [word(if last { hashes[i].word_or(1) } else { hashes[i].word_and(MASK32 - 1) })]
  }
  Ok(bytes.concat(parts))
}

## Builds `.gnu.hash` for exported names already in gnu_order. first_index is the dynamic symbol index of names[0].
export pure gnu(names: List[Str], first_index: Int) -> Result[Bytes, failure.LinkError] {
  gnu_hashed([gnu_hash(name) for name in names], first_index)
}
