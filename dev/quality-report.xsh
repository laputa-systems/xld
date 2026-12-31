##! Compares a native code-quality run (evaluation/native/quality) with conformance/quality.tsv.
##! Usage: xsh quality-report.xsh -- report|ratchet|record BASELINE CANDIDATE [ROUNDS]
##! report prints the per-kernel user-CPU medians next to the baseline; ratchet also exits 1 when an
##! engine fails, the printed checksums disagree across engines or with the baseline, the workload
##! count changed, or native user CPU regresses; record rewrites the target's baseline rows.

enum Engine { Interpreter, Native, Rust }
enum Kernel { Search, Adler, Wordmix, Listsum, Elfread, Merge }

const ENGINES: List[Engine] = [Interpreter, Native, Rust]
const KERNELS: List[Kernel] = [Search, Adler, Wordmix, Listsum, Elfread, Merge]

pure parse_kernel(name: Str) -> Kernel? {
  match name {
    "search" => Search
    "adler" => Adler
    "wordmix" => Wordmix
    "listsum" => Listsum
    "elfread" => Elfread
    "merge" => Merge
    else => null
  }
}

pure kernel_name(kernel: Kernel) -> Str {
  match kernel {
    Search => "search"
    Adler => "adler"
    Wordmix => "wordmix"
    Listsum => "listsum"
    Elfread => "elfread"
    Merge => "merge"
  }
}

pure parse_engine(name: Str) -> Engine? {
  match name {
    "interpreter" => Interpreter
    "xsh-native" => Native
    "rust" => Rust
    else => null
  }
}

pure engine_name(engine: Engine) -> Str {
  match engine {
    Interpreter => "interpreter"
    Native => "xsh-native"
    Rust => "rust"
  }
}

pure run_key(kernel: Kernel, engine: Engine) -> Str {
  f"{kernel_name(kernel)}.{engine_name(engine)}"
}

type Run = {round: Int, exit_code: Int, user_ms: Int, wall_ms: Int, value: Str}
type Candidate = {target: Str, kernels: List[Kernel], counts: Map[Str], rounds: Int, runs: Map[List[Run]]}

pure required_field(fields: List[Str], key: Str) -> Result[Str] {
  let prefix = key + "="
  var found = ""
  var seen = false
  for item in fields {
    if item.starts_with(prefix) {
      guard !seen else { fail f"duplicate field {key}" }
      seen = true
      found = item.byte_slice(prefix.byte_len())
    }
  }
  guard seen and !found.is_empty() else { fail f"missing field {key}" }
  found
}

pure required_int(fields: List[Str], key: Str) -> Result[Int] {
  let text = required_field(fields, key)?
  guard let value = text.parse_int_decimal() else { fail f"invalid integer field {key}" }
  guard value >= 0 else { fail f"invalid integer field {key}" }
  value
}

pure median(values: List[Int]) -> Int {
  return 0 when values.is_empty()
  var sorted = values
  var index = 1
  while index < sorted.len() {
    let item = sorted[index]
    var at = index - 1
    while at >= 0 and sorted[at] > item {
      sorted[at + 1] = sorted[at]
      at -= 1
    }
    sorted[at + 1] = item
    index += 1
  }
  sorted[sorted.len() / 2]
}

proc read_candidate(path: Path, expected_rounds: Int) -> Result[Candidate] {
  var target = ""
  var kernels = []
  var counts: Map[Str] = {}
  var runs: Map[List[Run]] = {}
  for line in path.lines()? {
    continue when line.is_empty()
    let fields = line.split("\t")
    if fields[0] == "# target" {
      guard fields.len() == 2 and target == "" and !fields[1].is_empty() else { fail "invalid or duplicate target header" }
      target = fields[1]
      continue
    }
    if fields[0] == "# native-quality" {
      guard fields.len() >= 2 else { fail "missing kernel name" }
      let kernel_text = fields[1]
      guard let kernel = parse_kernel(kernel_text) else { fail f"unknown or duplicate kernel {kernel_text}" }
      guard kernel not in kernels else { fail f"unknown or duplicate kernel {kernel_text}" }
      let count = required_field(fields, "count")?
      guard let number = count.parse_int_decimal() else { fail f"invalid count for {kernel_text}" }
      guard number > 0 else { fail f"invalid count for {kernel_text}" }
      guard required_int(fields, "rounds")? == expected_rounds else { fail f"unexpected rounds for {kernel_text}" }
      kernels += [kernel]
      counts[kernel_name(kernel)] = count
      continue
    }
    continue when line.starts_with("#")
    guard fields.len() >= 5 and fields[0] == "run" else { fail "invalid run row" }
    let kernel_text = fields[1]
    let engine_text = fields[3]
    guard let kernel = parse_kernel(kernel_text) else { fail f"unknown run {kernel_text} {engine_text}" }
    guard let engine = parse_engine(engine_text) else { fail f"unknown run {kernel_text} {engine_text}" }
    guard kernel in kernels else { fail f"unknown run {kernel_text} {engine_text}" }
    guard fields[2] == counts[kernel_name(kernel)] else { fail f"run count differs for {kernel_text}" }
    let round = required_int(fields, "round")?
    guard round > 0 and round <= expected_rounds else { fail f"invalid round for {kernel_text} {engine_text}" }
    let key = run_key(kernel, engine)
    var list = runs.get(key) ?? []
    for item in list { guard item.round != round else { fail f"duplicate round for {key}" } }
    list += [Run(
      round:,
      exit_code: required_int(fields, "exit")?,
      user_ms: required_int(fields, "user_ms")?,
      wall_ms: required_int(fields, "wall_ms")?,
      value: required_field(fields, "value")?,
    )]
    runs[key] = list
  }
  guard !target.is_empty() else { fail "missing target header" }
  for kernel in KERNELS {
    guard kernel in kernels else { fail f"missing kernel {kernel_name(kernel)}" }
    for engine in ENGINES {
      let key = run_key(kernel, engine)
      let list = runs.get(key) ?? []
      guard list.len() == expected_rounds else { fail f"incomplete rounds for {key}" }
    }
  }
  Ok(Candidate(target:, kernels:, counts:, rounds: expected_rounds, runs:))
}

proc read_baseline(path: Path, target: Str) -> Map[Str] {
  var rows: Map[Str] = {}
  return rows unless path.exists()
  for line in path.read_text().lines() {
    continue when line.is_empty()
    let fields = line.split("\t")
    continue when fields.len() < 4 or fields[0] != "baseline" or fields[1] != target
    for item in fields[3..] {
      let pair = item.split("=")
      if pair.len() == 2 { rows[f"{fields[2]}.{pair[0]}"] = pair[1] }
    }
  }
  rows
}

pure base_int(rows: Map[Str], key: Str) -> Int? {
  if let Ok(text) = rows.get(key) { text.parse_int_decimal() ?? null } else { null }
}

pure engine_users(found: Candidate, kernel: Kernel, engine: Engine) -> List[Int] {
  if let Ok(list) = found.runs.get(run_key(kernel, engine)) {
    [item.user_ms for item in list]
  } else { [] }
}

pure engine_value(found: Candidate, kernel: Kernel, engine: Engine) -> Str {
  if let Ok(list) = found.runs.get(run_key(kernel, engine)) {
    return list[0].value unless list.is_empty()
  }
  ""
}

pure engine_ok(found: Candidate, kernel: Kernel, engine: Engine) -> Bool {
  if let Ok(list) = found.runs.get(run_key(kernel, engine)) {
    return false when list.is_empty()
    for item in list { guard item.exit_code == 0 else { return false } }
    true
  } else { false }
}

pure engine_consistent(found: Candidate, kernel: Kernel, engine: Engine) -> Bool {
  if let Ok(list) = found.runs.get(run_key(kernel, engine)) {
    return false when list.is_empty()
    let first = list[0].value
    for item in list { guard item.value == first else { return false } }
    true
  } else { false }
}

# Prints the comparison and returns whether a checksum, exit-status or native user-CPU regression was seen.
proc report(found: Candidate, base: Map[Str]) -> Bool {
  var bad = false
  print f"quality {found.target}: {found.kernels.len()} kernels, {found.rounds} rounds"
  for kernel in found.kernels {
    let name = kernel_name(kernel)
    let count = found.counts.get(name) ?? ""
    let interp = engine_users(found, kernel, .Interpreter) |> median(_)
    let native = engine_users(found, kernel, .Native) |> median(_)
    let rust = engine_users(found, kernel, .Rust) |> median(_)
    let value = engine_value(found, kernel, .Interpreter)
    var engines_ok = true
    var values_agree = true
    for engine in ENGINES {
      let engine_text = engine_name(engine)
      if !engine_ok(found, kernel, engine) {
        print f"  ratchet: {name} {engine_text} missing or failed"
        engines_ok = false
        bad = true
      }
      if !engine_consistent(found, kernel, engine) {
        print f"  ratchet: {name} {engine_text} checksum changed across rounds"
        values_agree = false
        bad = true
      }
      let other = engine_value(found, kernel, engine)
      if other != value {
        print f"  ratchet: {name} {engine_text} checksum {other} differs from the interpreter's {value}"
        values_agree = false
        bad = true
      }
    }
    let ratio_interp = if native > 0 { f"{(interp + native / 2) / native}x" } else { "n/a" }
    let ratio_rust = if rust > 0 { f"{(native + rust / 2) / rust}x" } else { "n/a" }
    var delta = ""
    if let recorded_native = base_int(base, f"{name}.xsh_native_user_ms") {
      if recorded_native > 0 {
        let tenths = ((native - recorded_native) * 1000 + recorded_native / 2) / recorded_native
        let sign = if tenths < 0 { "-" } else { "+" }
        let magnitude = if tenths < 0 { -tenths } else { tenths }
        delta = f" native_vs_baseline={sign}{magnitude / 10}.{magnitude % 10}%"
      }
    }
    print f"  {name}: work={count} value={value} interp={interp} ms native={native} ms rust={rust} ms  interp/native={ratio_interp} native/rust={ratio_rust}{delta}"
    if let Ok(recorded_count) = base.get(f"{name}.count") {
      if recorded_count != count {
        print f"  ratchet: {name} workload changed from {recorded_count} to {count}"
        bad = true
      }
    } else {
      print f"  ratchet: {name} missing baseline count"
      bad = true
    }
    if let Ok(recorded_value) = base.get(f"{name}.value") {
      if recorded_value != value {
        print f"  ratchet: {name} checksum changed from {recorded_value} to {value}"
        bad = true
      }
    } else {
      print f"  ratchet: {name} missing baseline checksum"
      bad = true
    }
    if let recorded_native = base_int(base, f"{name}.xsh_native_user_ms") {
      let bound = recorded_native + recorded_native * 3 / 5 + 2
      if native > bound {
        print f"  ratchet: {name} native user CPU grew from {recorded_native} to {native} ms"
        bad = true
      } else if native < recorded_native - recorded_native / 5 - 2 {
        print f"  ratchet: {name} native user CPU shrank from {recorded_native} to {native} ms"
      }
    } else {
      print f"  ratchet: {name} missing or invalid baseline native user CPU"
      bad = true
    }
    if !engines_ok or !values_agree {
      print f"  ratchet: {name} checksums do not agree across engines"
    }
  }
  bad
}

proc record(found: Candidate, path: Path) {
  for kernel in found.kernels {
    let value = engine_value(found, kernel, .Interpreter)
    for engine in ENGINES {
      guard engine_ok(found, kernel, engine) and engine_consistent(found, kernel, engine) and engine_value(found, kernel, engine) == value else {
        fail f"cannot record failed or mismatched run for {kernel_name(kernel)} {engine_name(engine)}"
      }
    }
  }
  let lines = collect {
    for kernel in found.kernels {
      let name = kernel_name(kernel)
      let count = found.counts.get(name) ?? ""
      let value = engine_value(found, kernel, .Interpreter)
      let interp = engine_users(found, kernel, .Interpreter) |> median(_)
      let native = engine_users(found, kernel, .Native) |> median(_)
      let rust = engine_users(found, kernel, .Rust) |> median(_)
      yield f"baseline\t{found.target}\t{name}\tcount={count}\tvalue={value}\tinterpreter_user_ms={interp}\txsh_native_user_ms={native}\trust_user_ms={rust}"
    }
  }
  var kept = []
  if path.exists() {
    for line in path.read_text().lines() {
      continue when line.is_empty() or line.starts_with("#")
      let fields = line.split("\t")
      continue when fields.len() > 1 and fields[0] == "baseline" and fields[1] == found.target
      kept += [line]
    }
  }
  kept += lines
  let header = "# Native code-quality ratchet: the six Rust-parity kernels of evaluation/native/quality compared"
  let header2 = "# with equivalent Rust on the same inputs; updated by make quality-record after a paired run."
  let header3 = "# User CPU medians per engine (interpreter, native-program, Rust); value is the printed checksum."
  path.write(header + "\n" + header2 + "\n" + header3 + "\n" + kept.join("\n") + "\n")
  Ok(())
}

proc main() {
  let mode = args[0]
  let baseline = fp"{args[1]}"
  let candidate = fp"{args[2]}"
  let expected_rounds = if args.len() > 3 { args[3].parse_int_decimal() ?? 0 } else { 3 }
  if expected_rounds <= 0 { print "ratchet: invalid expected rounds"; exit 1 }
  guard let found = read_candidate(candidate, expected_rounds) else { |problem|
    print f"ratchet: invalid candidate: {problem.message}"
    exit 1
  }
  if mode == "record" {
    record(found, baseline)
    print f"quality: recorded baseline for {found.target} in {baseline}"
    return
  }
  let base = read_baseline(baseline, found.target)
  if mode == "report" {
    let _ = report(found, base)
    return
  }
  if base.is_empty() { fail f"quality-report: no baseline rows for {found.target} in {baseline}; record one first" }
  if report(found, base) {
    print f"ratchet: {found.target} native code quality regressed"
    exit 1
  }
  print f"ratchet: {found.target} no regression"
}

main()
