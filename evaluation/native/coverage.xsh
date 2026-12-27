##! Profile-weighted native compilation coverage for the unchanged xld linker.
##! Reads an `xsht profile --json` report of `xsh src/main.xsh` on the runtime fixture, the compiled
##! function names from `native-lex package` (`grep -o 'name: "..."' compiled.rs`), and the
##! `interpreted: NAME: construct, ...` lines of the same package run. Prints TSV rows:
##!   summary     compiled function count, share, and the exclusive time spent in compiled functions
##!   hotspot     the top functions by exclusive time, whether they compile, and their refusal
##!   construct   refusal constructs weighted by the exclusive time of the refused hotspots
##!   unlock      greedy admission order: exclusive time unlocked if the named construct were admitted
##! Usage: xsh coverage.xsh -- PROFILE.json COMPILED.txt INTERPRETED.txt OUT.tsv

type Site = {kind: Str, name: Str, file: Str, exclusive_ns: Int, inclusive_ns: Int, calls: Int}
type Profile = {sites: List[Site]}

proc profile_path() -> Path { Path.parse_bytes(bytes.from_text(args[0])) ?? p"profile.json" }
proc compiled_path() -> Path { Path.parse_bytes(bytes.from_text(args[1])) ?? p"compiled.txt" }
proc interpreted_path() -> Path { Path.parse_bytes(bytes.from_text(args[2])) ?? p"interpreted.txt" }
proc output_path() -> Path { if args.len() > 3 { Path.parse_bytes(bytes.from_text(args[3])) ?? p"coverage.tsv" } else { p"coverage.tsv" } }

# The module path as `xsht profile` and `native-lex package` both write it, from the last "/src/".
pure module_path(path: Str) -> Str {
  var at = -1
  var i = 0
  while i + 5 <= path.byte_len() {
    if path.byte_slice(i, 5) == "/src/" { at = i }
    i += 1
  }
  if at >= 0 { path.byte_slice(at + 1) } else { path }
}

proc main() {
  let text = profile_path().read_text()?
  let profile = json.decode(text)?.require(Profile)?
  var compiled: Map[Bool] = {}
  var compiled_names: List[Str] = []
  for line in compiled_path().lines()? {
    let name = line.trim()
    if !name.is_empty() { compiled[name] = true; compiled_names += [name] }
  }
  var blockers: Map[List[Str]] = {}
  var interpreted_names: List[Str] = []
  for line in interpreted_path().lines()? {
    if !line.starts_with("interpreted: ") { continue }
    let body = line.byte_slice(13)
    let colon = body.find(":")
    if colon == null { continue }
    let at = colon ?? 0
    let full = module_path(body.byte_slice(0, at).trim())
    let rest = body.byte_slice(at + 1).trim()
    blockers[full] = rest.split(", ")
    interpreted_names += [full]
  }
  # exclusive time of every pure/proc function the profile saw
  var exclusive: Map[Int] = {}
  var order: List[Str] = []
  for site in profile.sites {
    if site.kind != "pure" and site.kind != "proc" { continue }
    let full = module_path(site.file) + "." + site.name
    if !(full in exclusive) { order += [full]; exclusive[full] = 0 }
    exclusive[full] = (exclusive.get(full) ?? 0) + site.exclusive_ns
  }
  var total_ns = 0
  var compiled_ex_ns = 0
  for full in order {
    let ex = exclusive.get(full) ?? 0
    total_ns += ex
    if full in compiled { compiled_ex_ns += ex }
  }
  let known_total = compiled_names.len() + interpreted_names.len()
  let compiled_pct_x100 = if known_total > 0 { compiled_names.len() * 10000 / known_total } else { 0 }
  let weighted_pct_x100 = if total_ns > 0 { compiled_ex_ns * 10000 / total_ns } else { 0 }
  var rows: List[Str] = []
  rows += [f"summary\tcompiled={compiled_names.len()}\tinterpreted={interpreted_names.len()}\tcompiled_percent_x100={compiled_pct_x100}\tweighted_exclusive_percent_x100={weighted_pct_x100}\ttotal_exclusive_ns={total_ns}\tcompiled_exclusive_ns={compiled_ex_ns}"]

  # top hotspots by exclusive time
  var taken: Map[Bool] = {}
  var ranks: List[Str] = []
  var k = 0
  while k < 30 and k < order.len() {
    var best = ""
    var best_v = -1
    for full in order {
      if full in taken { continue }
      let v = exclusive.get(full) ?? 0
      if v > best_v { best_v = v; best = full }
    }
    if best == "" { break }
    taken[best] = true
    k += 1
    let is_compiled = best in compiled
    let blocker = if is_compiled { "compiled" } else { (blockers.get(best) ?? ["?"]).join(", ") }
    let pct_x10 = if total_ns > 0 { best_v * 1000 / total_ns } else { 0 }
    rows += [f"hotspot\t{k}\t{best_v}\t{pct_x10}\t{if is_compiled { "Y" } else { "n" }}\t{best}\t{blocker}"]
    ranks += [best]
  }

  # refusal constructs weighted by the exclusive time of the hotspots that did not compile
  var weights: Map[Int] = {}
  var counts: Map[Int] = {}
  for full in ranks {
    if full in compiled { continue }
    let ex = exclusive.get(full) ?? 0
    for token in blockers.get(full) ?? ["?"] {
      weights[token] = (weights.get(token) ?? 0) + ex
      counts[token] = (counts.get(token) ?? 0) + 1
    }
  }
  var done_tokens: Map[Bool] = {}
  var t = 0
  while t < 16 and t < weights.keys().len() {
    var best = ""
    var best_v = -1
    for token in weights.keys() {
      if token in done_tokens { continue }
      let v = weights.get(token) ?? 0
      if v > best_v { best_v = v; best = token }
    }
    if best == "" { break }
    done_tokens[best] = true
    t += 1
    let w_pct_x10 = if total_ns > 0 { best_v * 1000 / total_ns } else { 0 }
    rows += [f"construct\t{best}\t{best_v}\t{w_pct_x10}\t{counts.get(best) ?? 0}"]
  }

  # greedy unlock: admit one construct at a time, picking the one that completes the most exclusive
  # time among functions whose only remaining blocker it is; report the cumulative share
  var remaining: Map[List[Str]] = {}
  for full in interpreted_names {
    if full in compiled { continue }
    if full in blockers and full in exclusive { remaining[full] = blockers[full] ?? [] }
  }
  var admitted: Map[Bool] = {}
  var cumulative = compiled_ex_ns
  var step = 0
  while step < 16 {
    var cand: Map[Int] = {}
    var cand_n: Map[Int] = {}
    for full in remaining.keys() {
      var pending: List[Str] = []
      for token in remaining.get(full) ?? [] {
        if !(token in admitted) { pending += [token] }
      }
      if pending.len() == 1 {
        let token = pending[0]
        cand[token] = (cand.get(token) ?? 0) + (exclusive.get(full) ?? 0)
        cand_n[token] = (cand_n.get(token) ?? 0) + 1
      }
    }
    if cand.keys().len() == 0 { break }
    var best = ""
    var best_v = -1
    for token in cand.keys() {
      let v = cand.get(token) ?? 0
      if v > best_v { best_v = v; best = token }
    }
    if best == "" { break }
    admitted[best] = true
    step += 1
    var unlocked_ns = 0
    var unlocked_n = 0
    var done: List[Str] = []
    for full in remaining.keys() {
      var all_admitted = true
      for token in remaining.get(full) ?? [] {
        if !(token in admitted) { all_admitted = false }
      }
      if all_admitted {
        unlocked_ns += exclusive.get(full) ?? 0
        unlocked_n += 1
        done += [full]
      }
    }
    for full in done { remaining = remaining.remove(full) }
    cumulative += unlocked_ns
    let cum_pct_x10 = if total_ns > 0 { cumulative * 1000 / total_ns } else { 0 }
    rows += [f"unlock\t{step}\t{unlocked_ns}\t{unlocked_n}\t{cum_pct_x10}\t{best}"]
  }
  output_path().write(rows.join("\n") + "\n")?
  print f"native-coverage: compiled {compiled_names.len()} of {known_total} functions ({compiled_pct_x100 / 100}.{compiled_pct_x100 % 100}%), profile-weighted {weighted_pct_x100 / 100}.{weighted_pct_x100 % 100}% of exclusive time"
}

main()
