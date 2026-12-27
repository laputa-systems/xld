##! Micro kernel harness for the native-execution experiment: a binary search over a dense Int list,
##! the shape of xld's merge.locate (src/layout/merge.xsh), called in a loop. Run the script with
##! xsh (interpreted) and as a native-program executable built from `native-lex package`, and compare
##! the printed checksum and wall time.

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

pure bench(count: Int) -> Int {
  var starts: List[Int] = []
  var i = 0
  while i < 256 {
    starts += [i * 16]
    i += 1
  }
  var total = 0
  var n = 0
  while n < count {
    total += locate(starts, 4096, (n * 37) % 4096)
    n += 1
  }
  total
}

proc main() {
  let count = if args.len() > 0 { args[0] as Int } else { 1000000 }
  print f"{bench(count)}"
}

main()
