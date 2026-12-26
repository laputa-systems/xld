##! Compares a runtime-fixture performance run with conformance/perf.tsv.
##! Usage: xsh perf-report.xsh -- report|ratchet|record BASELINE CANDIDATE
##! report prints the paired numbers with the baseline; ratchet also exits 1 on a deterministic regression; record
##! rewrites the target's baseline rows from the candidate.

const ORDER = ["enter", "load", "select", "prepass", "gc", "icf", "merge", "resolve", "dynamic", "resolve2", "layout", "relocate", "pack", "emit", "stamp", "publish"]

type Run = {round: Int, exit_code: Int, wall_ms: Int, user_ms: Int, system_ms: Int, max_rss_bytes: Int, output_bytes: Int, sha256: Str, load: Str}
type Stage = {name: Str, mono_ns: Int, cpu_ticks: Int}
type Candidate = {target: Str, runs: Map[Run], stats: Map[Int], checks: List[Str], phases: Map[List[Stage]], rounds: Int}
type Sets = {mold_wall: List[Int], xld_wall: List[Int], mold_cpu: List[Int], xld_cpu: List[Int], mold_rss: List[Int], xld_rss: List[Int]}
type Totals = {wall_ns: Map[Int], cpu_ticks: Map[Int], names: List[Str]}

pure int_of(text: Str) -> Int {
  match text.parse_int() {
    Ok(value) => value,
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
  var rounds = 0
  var runs: Map[Run] = {}
  var stats: Map[Int] = {}
  var checks: List[Str] = []
  var phases: Map[List[Stage]] = {}
  for line in path.read_text()?.lines() {
    if line.is_empty() { continue }
    let fields = line.split("\t")
    if fields[0] == "# perf" and fields.len() > 2 {
      target = fields[1]
      rounds = int_field(fields, "rounds")
      continue
    }
    if fields.len() < 2 { continue }
    if fields[0] == "run" {
      target = fields[1]
      let round = int_field(fields, "round")
      runs[f"{fields[2]} {round}"] = Run(
        round: round,
        exit_code: int_field(fields, "exit"),
        wall_ms: int_field(fields, "wall_ms"),
        user_ms: int_field(fields, "user_ms"),
        system_ms: int_field(fields, "system_ms"),
        max_rss_bytes: int_field(fields, "max_rss_bytes"),
        output_bytes: int_field(fields, "output_bytes"),
        sha256: field(fields, "sha256"),
        load: field(fields, "load"),
      )
    } else if fields[0] == "stats" {
      target = fields[1]
      for item in fields[2..] {
        let pair = item.split("=")
        if pair.len() == 2 { stats[pair[0]] = int_of(pair[1]) }
      }
    } else if fields[0] == "check" {
      target = fields[1]
      checks += [fields[2..].join(" ")]
    } else if fields[0] == "phase" {
      target = fields[1]
      let round = int_field(fields, "round")
      let key = f"{round}"
      var list = phases.get(key) ?? []
      list += [Stage(name: fields[3], mono_ns: int_of(fields[4]), cpu_ticks: int_of(fields[5]))]
      phases[key] = list
    }
  }
  Ok(Candidate(target: target, runs: runs, stats: stats, checks: checks, phases: phases, rounds: rounds))
}

proc sets_of(runs: Map[Run], rounds: Int) -> Sets {
  var mold_wall: List[Int] = []
  var xld_wall: List[Int] = []
  var mold_cpu: List[Int] = []
  var xld_cpu: List[Int] = []
  var mold_rss: List[Int] = []
  var xld_rss: List[Int] = []
  for round in range(1, rounds + 1) {
    match runs.get(f"mold {round}") {
      Ok(found) => {
        mold_wall += [found.wall_ms]
        mold_cpu += [found.user_ms + found.system_ms]
        mold_rss += [found.max_rss_bytes]
      }
      Err(_) => ()
    }
    match runs.get(f"xld {round}") {
      Ok(found) => {
        xld_wall += [found.wall_ms]
        xld_cpu += [found.user_ms + found.system_ms]
        xld_rss += [found.max_rss_bytes]
      }
      Err(_) => ()
    }
  }
  Sets(mold_wall: mold_wall, xld_wall: xld_wall, mold_cpu: mold_cpu, xld_cpu: xld_cpu, mold_rss: mold_rss, xld_rss: xld_rss)
}

proc phase_totals(stages: List[Stage]) -> Totals {
  var wall_ns: Map[Int] = {}
  var cpu_ticks: Map[Int] = {}
  var names: List[Str] = []
  var index = 1
  while index < stages.len() {
    let previous = stages[index - 1]
    let current = stages[index]
    names += [current.name]
    wall_ns[current.name] = current.mono_ns - previous.mono_ns
    cpu_ticks[current.name] = current.cpu_ticks - previous.cpu_ticks
    index += 1
  }
  Totals(wall_ns: wall_ns, cpu_ticks: cpu_ticks, names: names)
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

pure load_whole(text: Str) -> Int? {
  let dot = text.find(".")
  let head = if dot == null { text } else { text.byte_slice(0, dot ?? 0) }
  match head.parse_int() {
    Ok(value) => value,
    Err(_) => null
  }
}

pure base_int(rows: Map[Str], key: Str) -> Int? {
  match rows.get(key) {
    Ok(text) => text.parse_int() ?? null,
    Err(_) => null
  }
}

# Prints the comparison and returns whether a deterministic regression was seen.
proc report(found: Candidate, base: Map[Str]) -> Bool {
  var bad = false
  let sets = sets_of(found.runs, found.rounds)
  var max_load: Int? = null
  for index in range(1, found.rounds + 1) {
    for linker in ["mold", "xld"] {
      match found.runs.get(f"{linker} {index}") {
        Ok(item) => {
          let value = load_whole(item.load) ?? -1
          if value >= 0 and (max_load == null or value > (max_load ?? 0)) { max_load = value }
        }
        Err(_) => ()
      }
    }
  }
  let load_text = if max_load == null { "unknown" } else { f"{max_load ?? 0}" }
  print f"perf {found.target}: {found.rounds} rounds, {found.runs.len()} measured links, max load {load_text}"
  print f"  mold: wall={median(sets.mold_wall)} ms  cpu={median(sets.mold_cpu)} ms  max_rss={median(sets.mold_rss) / 1024} KiB"
  print f"  xld:  wall={median(sets.xld_wall)} ms  cpu={median(sets.xld_cpu)} ms  max_rss={median(sets.xld_rss) / 1024} KiB"
  let xld = found.runs.get("xld 1") ?? null
  let mold = found.runs.get("mold 1") ?? null
  if xld == null or mold == null {
    print "  ratchet: candidate lacks an xld or mold run row"
    return true
  }
  let xld_run = xld ?? Run(round: 0, exit_code: 1, wall_ms: 0, user_ms: 0, system_ms: 0, max_rss_bytes: 0, output_bytes: 0, sha256: "", load: "")
  let mold_run = mold ?? xld_run
  if xld_run.exit_code != 0 or mold_run.exit_code != 0 {
    print f"  ratchet: exit codes mold={mold_run.exit_code} xld={xld_run.exit_code}"
    bad = true
  }
  print f"  output: mold={mold_run.output_bytes} B xld={xld_run.output_bytes} B"
  print f"  xld sha256: {xld_run.sha256}"
  if let baseline = base_int(base, "xld.output_bytes") {
    if xld_run.output_bytes > baseline {
      print f"  ratchet: xld output grew from {baseline} to {xld_run.output_bytes} B"
      bad = true
    } else if xld_run.output_bytes < baseline {
      print f"  ratchet: xld output shrank from {baseline} to {xld_run.output_bytes} B"
    } else {
      let baseline_sha = base.get("xld.output_sha256") ?? ""
      if baseline_sha != "" and xld_run.sha256 != baseline_sha {
        print "  ratchet: xld output bytes changed"
        bad = true
      } else {
        print "  ratchet: xld output identity unchanged"
      }
    }
  }
  if let baseline = base_int(base, "mold.output_bytes") {
    if mold_run.output_bytes != baseline {
      print f"  ratchet: mold output changed from {baseline} to {mold_run.output_bytes} B"
      bad = true
    }
  }
  let exec_bytes = found.stats.get("exec_alloc_bytes") ?? 0
  let exec_count = found.stats.get("exec_alloc_count") ?? 0
  let exec_peak = found.stats.get("exec_peak_bytes") ?? 0
  print f"  alloc (execution): bytes={exec_bytes} count={exec_count} peak={exec_peak}"
  if let baseline = base_int(base, "xld.exec_alloc_bytes") {
    if exec_bytes > baseline + baseline / 200 {
      print f"  ratchet: execution alloc bytes grew from {baseline} to {exec_bytes}"
      bad = true
    } else if exec_bytes < baseline - baseline / 200 {
      print f"  ratchet: execution alloc bytes shrank from {baseline} to {exec_bytes}"
    } else {
      print "  ratchet: execution alloc bytes unchanged"
    }
  }
  if let baseline = base_int(base, "xld.exec_alloc_count") {
    if exec_count > baseline + baseline / 200 {
      print f"  ratchet: execution alloc count grew from {baseline} to {exec_count}"
      bad = true
    } else if exec_count < baseline - baseline / 200 {
      print f"  ratchet: execution alloc count shrank from {baseline} to {exec_count}"
    } else {
      print "  ratchet: execution alloc count unchanged"
    }
  }
  if let baseline = base_int(base, "xld.exec_peak_bytes") {
    if exec_peak > baseline + baseline / 20 + 1048576 {
      print f"  ratchet: execution alloc peak grew from {baseline} to {exec_peak}"
      bad = true
    }
  }
  let checks_text = found.checks.join("; ")
  print f"  checks: {checks_text}"
  for entry in found.checks {
    let words = entry.split(" ")
    for word in words {
      if word == "verify=fail" or word == "behavior=fail" or word == "compare=fail" {
        print f"  ratchet: {word}"
        bad = true
      }
    }
  }
  print "  note: wall/CPU ticks move with host contention; the ratchet gates total phase CPU above 1.5x, a single phase above 3x, and execution allocations above 0.5%"
  var saw_verify = false
  var saw_compare = false
  var saw_behavior = false
  for entry in found.checks {
    if "verify=ok" in entry { saw_verify = true }
    if "compare=ok" in entry { saw_compare = true }
    if "behavior=ok" in entry { saw_behavior = true }
  }
  if !saw_verify or !saw_compare or !saw_behavior {
    print "  ratchet: candidate is missing a verify, compare or behavior check"
    bad = true
  }
  let round_one = found.phases.get("1") ?? []
  if !round_one.is_empty() {
    let totals = phase_totals(round_one)
    var wall_total = 0
    var cpu_total = 0
    print "  phase (round 1): wall_ms cpu_ticks  baseline_wall_ms baseline_cpu_ticks"
    for name in ORDER {
      if name in totals.wall_ns {
        let wall_ms = ((totals.wall_ns.get(name) ?? 0) + 500000) / 1000000
        let cpu = totals.cpu_ticks.get(name) ?? 0
        wall_total += wall_ms
        cpu_total += cpu
        let baseline_wall = base.get(f"phase_wall_ms.{name}") ?? "-"
        let baseline_cpu = base.get(f"phase_cpu_ticks.{name}") ?? "-"
        print f"    {name}\t{wall_ms}\t{cpu}\t{baseline_wall}\t{baseline_cpu}"
      }
    }
    print f"  phase total: {wall_total} ms wall, {cpu_total} ticks cpu"
    for name in ORDER {
      if name in totals.cpu_ticks {
        let baseline = base_int(base, f"phase_cpu_ticks.{name}")
        if baseline != null {
          let was = baseline ?? 0
          let now = totals.cpu_ticks.get(name) ?? 0
          if now > was * 3 + 20 {
            print f"  ratchet: phase {name} CPU ticks grew from {was} to {now}"
            bad = true
          }
        }
      }
    }
    if let baseline = base_int(base, "phase_cpu_ticks.total") {
      if cpu_total > baseline * 3 / 2 + 20 {
        print f"  ratchet: total phase CPU ticks grew from {baseline} to {cpu_total}"
        bad = true
      } else if cpu_total < baseline * 9 / 10 {
        let tenths = (baseline - cpu_total) * 1000 / baseline
        print f"  note: total phase CPU ticks {cpu_total} are below baseline {baseline} ({tenths / 10}.{tenths % 10}% less)"
      }
    }
  } else {
    print "  ratchet: candidate has no phase marks"
    bad = true
  }
  bad
}

proc record(found: Candidate, path: Path) -> Result[Unit] {
  let sets = sets_of(found.runs, found.rounds)
  let xld = found.runs.get("xld 1") ?? null
  let mold = found.runs.get("mold 1") ?? null
  if xld == null or mold == null { fail "record: candidate has no xld and mold run rows" }
  let xld_run = xld ?? Run(round: 0, exit_code: 1, wall_ms: 0, user_ms: 0, system_ms: 0, max_rss_bytes: 0, output_bytes: 0, sha256: "", load: "")
  let mold_run = mold ?? xld_run
  let exec_bytes = found.stats.get("exec_alloc_bytes") ?? 0
  let exec_count = found.stats.get("exec_alloc_count") ?? 0
  let exec_peak = found.stats.get("exec_peak_bytes") ?? 0
  var lines: List[Str] = []
  lines += [f"baseline\t{found.target}\tmold\twall_ms={median(sets.mold_wall)}\tuser_system_ms={median(sets.mold_cpu)}\tmax_rss_bytes={median(sets.mold_rss)}\toutput_bytes={mold_run.output_bytes}\toutput_sha256={mold_run.sha256}"]
  lines += [f"baseline\t{found.target}\txld\twall_ms={median(sets.xld_wall)}\tuser_system_ms={median(sets.xld_cpu)}\tmax_rss_bytes={median(sets.xld_rss)}\toutput_bytes={xld_run.output_bytes}\toutput_sha256={xld_run.sha256}\texec_alloc_bytes={exec_bytes}\texec_alloc_count={exec_count}\texec_peak_bytes={exec_peak}"]
  let round_one = found.phases.get("1") ?? []
  if !round_one.is_empty() {
    let totals = phase_totals(round_one)
    var wall_items: List[Str] = []
    var cpu_items: List[Str] = []
    var wall_total = 0
    var cpu_total = 0
    for name in ORDER {
      if name in totals.wall_ns {
        let wall_ms = ((totals.wall_ns.get(name) ?? 0) + 500000) / 1000000
        let cpu = totals.cpu_ticks.get(name) ?? 0
        wall_total += wall_ms
        cpu_total += cpu
        wall_items += [f"{name}={wall_ms}"]
        cpu_items += [f"{name}={cpu}"]
      }
    }
    wall_items += [f"total={wall_total}"]
    cpu_items += [f"total={cpu_total}"]
    let wall_joined = wall_items.join("\t")
    let cpu_joined = cpu_items.join("\t")
    lines += [f"baseline\t{found.target}\tphase_wall_ms\t{wall_joined}"]
    lines += [f"baseline\t{found.target}\tphase_cpu_ticks\t{cpu_joined}"]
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
  let header = "# Performance baseline for the runtime fixture; updated by make perf-record after a paired run."
  path.write(header + "\n" + kept.join("\n") + "\n")?
  Ok(())
}

proc main() {
  let mode = args[0]
  let baseline = fp"{args[1]}"
  let candidate = fp"{args[2]}"
  let found = read_candidate(candidate)?
  if found.target == "" { fail "perf-report: candidate has no perf header" }
  if mode == "record" {
    record(found, baseline)?
    print f"perf: recorded baseline for {found.target} in {baseline}"
    return
  }
  let base = read_baseline(baseline, found.target)
  if mode == "report" {
    let _ = report(found, base)
    return
  }
  if base.is_empty() { fail f"perf-report: no baseline rows for {found.target} in {baseline}; record one first" }
  if report(found, base) {
    print f"ratchet: {found.target} performance regressed"
    exit 1
  }
  print f"ratchet: {found.target} no regression"
}

main()
