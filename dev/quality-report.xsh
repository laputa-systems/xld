##! Compares a native code-quality run (evaluation/native/quality) with conformance/quality.tsv.
##! Usage: xsh quality-report.xsh -- report|ratchet|record BASELINE CANDIDATE
##! report prints the per-kernel user-CPU medians next to the baseline; ratchet also exits 1 when an
##! engine fails, the printed checksums disagree across engines or with the baseline, the workload
##! count changed, or native user CPU regresses; record rewrites the target's baseline rows.

const ENGINES = ["interpreter", "xsh-native", "rust"]

type Run = {round: Int, exit_code: Int, user_ms: Int, wall_ms: Int, value: Str}
type Candidate = {target: Str, kernels: List[Str], counts: Map[Str], rounds: Int, runs: Map[List[Run]]}

pure int_of(text: Str) -> Int {
  match text.parse_int() {
    Ok(value) => value
    Err(_) => 0
  }
}

pure field(fields: List[Str], key: Str) -> Str {
  let prefix = key + "="
  for item in fields {
    if item.starts_with(prefix) { return item.byte_slice(prefix.byte_len()) }
  }
  ""
}

pure int_field(fields: List[Str], key: Str) -> Int {
  int_of(field(fields, key))
}

pure median(values: List[Int]) -> Int {
  if values.is_empty() { return 0 }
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

proc read_candidate(path: Path) -> Result[Candidate] {
  var target = ""
  var kernels: List[Str] = []
  var counts: Map[Str] = {}
  var runs: Map[List[Run]] = {}
  var rounds = 0
  for line in path.read_text()?.lines() {
    if line.is_empty() { continue }
    let fields = line.split("\t")
    if fields.len() >= 2 and fields[0] == "# target" {
      target = fields[1]
      continue
    }
    if fields.len() > 2 and fields[0] == "# native-quality" {
      let kernel = fields[1]
      if kernel not in kernels { kernels += [kernel] }
      counts[kernel] = field(fields, "count")
      let reported = int_field(fields, "rounds")
      if reported > rounds { rounds = reported }
      continue
    }
    if fields.len() < 5 or fields[0] != "run" { continue }
    let key = f"{fields[1]}.{fields[3]}"
    var list = runs.get(key) ?? []
    list += [Run(
      round: int_field(fields, "round"),
      exit_code: int_field(fields, "exit"),
      user_ms: int_field(fields, "user_ms"),
      wall_ms: int_field(fields, "wall_ms"),
      value: field(fields, "value"),
    )]
    runs[key] = list
  }
  Ok(Candidate(target: target, kernels: kernels, counts: counts, rounds: rounds, runs: runs))
}

proc read_baseline(path: Path, target: Str) -> Map[Str] {
  var rows: Map[Str] = {}
  if !path.exists() { return rows }
  for line in path.read_text().lines() {
    if line.is_empty() { continue }
    let fields = line.split("\t")
    if fields.len() < 4 or fields[0] != "baseline" or fields[1] != target { continue }
    for item in fields[3..] {
      let pair = item.split("=")
      if pair.len() == 2 { rows[f"{fields[2]}.{pair[0]}"] = pair[1] }
    }
  }
  rows
}

pure base_int(rows: Map[Str], key: Str) -> Int? {
  match rows.get(key) {
    Ok(text) => text.parse_int() ?? null
    Err(_) => null
  }
}

pure engine_users(found: Candidate, kernel: Str, engine: Str) -> List[Int] {
  var values: List[Int] = []
  match found.runs.get(f"{kernel}.{engine}") {
    Ok(list) => {
      for item in list { values += [item.user_ms] }
    }
    Err(_) => ()
  }
  values
}

pure engine_value(found: Candidate, kernel: Str, engine: Str) -> Str {
  match found.runs.get(f"{kernel}.{engine}") {
    Ok(list) => {
      if list.len() > 0 { return list[0].value }
    }
    Err(_) => ()
  }
  ""
}

pure engine_ok(found: Candidate, kernel: Str, engine: Str) -> Bool {
  match found.runs.get(f"{kernel}.{engine}") {
    Ok(list) => {
      if list.is_empty() { return false }
      for item in list {
        if item.exit_code != 0 { return false }
      }
      true
    }
    Err(_) => false
  }
}

pure engine_consistent(found: Candidate, kernel: Str, engine: Str) -> Bool {
  match found.runs.get(f"{kernel}.{engine}") {
    Ok(list) => {
      if list.is_empty() { return false }
      let first = list[0].value
      for item in list {
        if item.value != first { return false }
      }
      true
    }
    Err(_) => false
  }
}

# Prints the comparison and returns whether a checksum, exit-status or native user-CPU regression was seen.
proc report(found: Candidate, base: Map[Str]) -> Bool {
  var bad = false
  print f"quality {found.target}: {found.kernels.len()} kernels, {found.rounds} rounds"
  for kernel in found.kernels {
    let count = found.counts.get(kernel) ?? ""
    let interp = median(engine_users(found, kernel, "interpreter"))
    let native = median(engine_users(found, kernel, "xsh-native"))
    let rust = median(engine_users(found, kernel, "rust"))
    let value = engine_value(found, kernel, "interpreter")
    var engines_ok = true
    var values_agree = true
    for engine in ENGINES {
      if !engine_ok(found, kernel, engine) {
        print f"  ratchet: {kernel} {engine} missing or failed"
        engines_ok = false
        bad = true
      }
      if !engine_consistent(found, kernel, engine) {
        print f"  ratchet: {kernel} {engine} checksum changed across rounds"
        values_agree = false
        bad = true
      }
      let other = engine_value(found, kernel, engine)
      if other != value {
        print f"  ratchet: {kernel} {engine} checksum {other} differs from the interpreter's {value}"
        values_agree = false
        bad = true
      }
    }
    let ratio_interp = if native > 0 { f"{(interp + native / 2) / native}x" } else { "n/a" }
    let ratio_rust = if rust > 0 { f"{(native + rust / 2) / rust}x" } else { "n/a" }
    var delta = ""
    if let recorded_native = base_int(base, f"{kernel}.xsh_native_user_ms") {
      if recorded_native > 0 {
        let tenths = ((native - recorded_native) * 1000 + recorded_native / 2) / recorded_native
        let sign = if tenths < 0 { "-" } else { "+" }
        let magnitude = if tenths < 0 { -tenths } else { tenths }
        delta = f" native_vs_baseline={sign}{magnitude / 10}.{magnitude % 10}%"
      }
    }
    print f"  {kernel}: work={count} value={value} interp={interp} ms native={native} ms rust={rust} ms  interp/native={ratio_interp} native/rust={ratio_rust}{delta}"
    match base.get(f"{kernel}.count") {
      Ok(recorded_count) => {
        if recorded_count != count {
          print f"  ratchet: {kernel} workload changed from {recorded_count} to {count}"
          bad = true
        }
      }
      Err(_) => ()
    }
    match base.get(f"{kernel}.value") {
      Ok(recorded_value) => {
        if recorded_value != value {
          print f"  ratchet: {kernel} checksum changed from {recorded_value} to {value}"
          bad = true
        }
      }
      Err(_) => ()
    }
    if let recorded_native = base_int(base, f"{kernel}.xsh_native_user_ms") {
      let bound = recorded_native + recorded_native * 3 / 5 + 2
      if native > bound {
        print f"  ratchet: {kernel} native user CPU grew from {recorded_native} to {native} ms"
        bad = true
      } else if native < recorded_native - recorded_native / 5 - 2 {
        print f"  ratchet: {kernel} native user CPU shrank from {recorded_native} to {native} ms"
      }
    }
    if !engines_ok or !values_agree {
      print f"  ratchet: {kernel} checksums do not agree across engines"
    }
  }
  var recorded_any = false
  for kernel in found.kernels {
    if f"{kernel}.xsh_native_user_ms" in base { recorded_any = true }
  }
  if !recorded_any {
    print f"  ratchet: no baseline rows for {found.target}; record one first"
    bad = true
  }
  bad
}

proc record(found: Candidate, path: Path) -> Result[Unit] {
  var lines: List[Str] = []
  for kernel in found.kernels {
    let count = found.counts.get(kernel) ?? ""
    let value = engine_value(found, kernel, "interpreter")
    let interp = median(engine_users(found, kernel, "interpreter"))
    let native = median(engine_users(found, kernel, "xsh-native"))
    let rust = median(engine_users(found, kernel, "rust"))
    lines += [f"baseline\t{found.target}\t{kernel}\tcount={count}\tvalue={value}\tinterpreter_user_ms={interp}\txsh_native_user_ms={native}\trust_user_ms={rust}"]
  }
  var kept: List[Str] = []
  if path.exists() {
    for line in path.read_text().lines() {
      if line.is_empty() or line.starts_with("#") { continue }
      let fields = line.split("\t")
      if fields.len() > 1 and fields[0] == "baseline" and fields[1] == found.target { continue }
      kept += [line]
    }
  }
  kept += lines
  let header = "# Native code-quality ratchet: the six Rust-parity kernels of evaluation/native/quality compared"
  let header2 = "# with equivalent Rust on the same inputs; updated by make quality-record after a paired run."
  let header3 = "# User CPU medians per engine (interpreter, native-program, Rust); value is the printed checksum."
  path.write(header + "\n" + header2 + "\n" + header3 + "\n" + kept.join("\n") + "\n")?
  Ok(())
}

proc main() {
  let mode = args[0]
  let baseline = fp"{args[1]}"
  let candidate = fp"{args[2]}"
  let found = read_candidate(candidate)?
  if found.target == "" { fail "quality-report: candidate has no target header" }
  if found.kernels.is_empty() { fail "quality-report: candidate has no kernel rows" }
  if mode == "record" {
    record(found, baseline)?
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
