##! Reduced benchmarks for XSH evaluator costs reported to the XSH lane: per-call frame
##! allocations of small typed helpers (enum matches, early returns, `or` in arms) and copies
##! during indexed List writes. Run each mode under `xsht runtime-stats --json` and divide
##! alloc_bytes/alloc_count by the iteration count:
##!   xsh dev/perf-frame-repro.xsh -- <mode> [N]
##! Modes: binary-control, early-return, enum-match-bool, enum-match-or, enum-match-payload,
##! match-or-inline, push-int, indexed-write, map-insert, comprehension-unpack.

enum E { A, B }

pure binary_control(x: Int) -> Bool { x == 1 or x == 2 }

pure early_return(x: Int) -> Bool { if x == 1 { return true }; x == 2 }

pure enum_match_bool(e: E) -> Bool { match e { A => true, B => false } }

pure enum_match_or(e: E, x: Int) -> Bool { match e { A => x == 1 or x == 2, B => false } }

type Payload = { tag: E, values: List[Bool] }

pure enum_match_payload(p: Payload) -> Bool { match p.tag { A => p.values[0], B => p.values[1] } }

proc iteration_count() -> Int {
  if args.len() > 1 { args[1] as Int } else { 200000 }
}

proc main() {
  let mode = if args.len() > 0 { args[0] } else { "binary-control" }
  let n = iteration_count()
  var total = 0
  if mode == "binary-control" {
    for i in range(n) { if binary_control(i) { total += 1 } }
  } else if mode == "early-return" {
    for i in range(n) { if early_return(i) { total += 1 } }
  } else if mode == "enum-match-bool" {
    for i in range(n) { if enum_match_bool(if i % 2 == 0 { A } else { B }) { total += 1 } }
  } else if mode == "enum-match-or" {
    for i in range(n) { if enum_match_or(A, i) { total += 1 } }
  } else if mode == "enum-match-payload" {
    let payload = Payload(tag: A, values: [true, false])
    for i in range(n) { if enum_match_payload(payload) { total += 1 } }
  } else if mode == "match-or-inline" {
    for i in range(n) { if match A { A => i == 1 or i == 2, B => false } { total += 1 } }
  } else if mode == "push-int" {
    var items: List[Int] = []
    for i in range(n) { items += [i] }
    total = items.len()
  } else if mode == "indexed-write" {
    let lengths = [(i % 9) + 1 for i in range(300)]
    var offsets = [i for i in range(16)]
    var slots = [0 for _ in range(301)]
    for _ in range(n / 300) {
      for index, length in lengths {
        if length != 0 {
          slots[offsets[length] % 301] = index
          offsets[length] = (offsets[length] + 1) % 301
        }
      }
    }
    total = slots[0]
  } else if mode == "map-insert" {
    var slots: Map[Int, Int] = {}
    for i in range(n) { slots[i] = i }
    total = slots.len()
  } else if mode == "comprehension-unpack" {
    let data = bytes.from_ints([(i * 37 + 11) % 256 for i in range(4096)]) ?? b""
    let values = [bytes.unpack_le(data, width: 8, offset: (i % 100) * 24) ?? 0 for i in range(n)]
    total = values.len()
  } else {
    fail f"unknown mode: {mode}"
  }
  print f"{total}"
}

main()
