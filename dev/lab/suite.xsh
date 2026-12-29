# In the lab: runs link cases with one linker and writes one result row per case.
# Usage: xsh suite.xsh -- xld|hybrid|donor|reject|hollow OUT_FILE [--only TEXT] [--list FILE] [--jobs N] [--log-argv]
# A case is a tests/ladder rung, run for both machines, or a donor ELF test, run for this machine only.

type Case = {id: Str, machine: Str, script: Path, ladder: Bool}
type Outcome = {id: Str, machine: Str, mode: Str, status: Str, sha256: Str, detail: Str}

# A donor case that takes under a minute alone (donor/exception compiles a dozen C++ variants) exceeded 120 s
# when eight cases shared a loaded host, then 300 s when the host load stayed above 50 from other campaigns; the cap
# guards hangs, not speed. XLD_CASE_SECONDS overrides it for landings on a contended host.
const CASE_SECONDS = 900

proc case_seconds() -> Int {
  match env.get("XLD_CASE_SECONDS") {
    Ok(text) => match text.parse_int() {
      Ok(value) => if value > 0 { value } else { CASE_SECONDS },
      Err(_) => CASE_SECONDS,
    }
    Err(_) => CASE_SECONDS,
  }
}

proc host_machine() -> Str {
  run.text uname -m |> trim()
}

proc all_cases(host: Str) -> List[Case] {
  var cases: List[Case] = []
  for entry in fs.children(p"/xld/tests/ladder")? |> sort-by .name {
    if !entry.name.ends_with(".sh") { continue }
    for machine in ["aarch64", "x86_64"] {
      cases += [Case(id: "ladder/" + entry.name.byte_slice(0, entry.name.byte_len() - 3), machine: machine, script: entry.path, ladder: true)]
    }
  }
  for entry in fs.children(p"/opt/donor/tests/elf")? |> sort-by .name {
    if !entry.name.ends_with(".sh") { continue }
    if entry.name.starts_with("arch-") and !entry.name.starts_with(f"arch-{host}-") { continue }
    cases += [Case(id: "donor/" + entry.name.byte_slice(0, entry.name.byte_len() - 3), machine: host, script: entry.path, ladder: false)]
  }
  cases
}

pure reason(log: Str) -> Str {
  var last = ""
  for line in log.lines() {
    let text = line.trim().replace("\t", with: " ")
    if text.starts_with("xld: error: ") { return text }
    if !text.is_empty() and !text.starts_with("+") { last = text }
  }
  last
}

# A case is its script and the files the script includes.
proc digest(case: Case) -> Str {
  let folder = case.script.parent()
  var parts = [case.script.read_bytes()?, (folder / "common.inc").read_bytes()?]
  if case.ladder { parts += [(folder / "sys.h").read_bytes()?] }
  hash.sha256(bytes.concat(parts)).hex()
}

proc run_case(case: Case, linker: Str, host: Str, results: Path, log_argv: Bool) -> Outcome {
  let mode = if case.machine == host { "native" } else { "emulated" }
  let log_name = f"{case.id.replace("/", with: ".")}.{case.machine}"
  tempdir directory {
    let shim = p"/xld/dev/lab/ld.sh"
    for name in ["ld", "mold"] { (directory / name).symlink(to: shim)? }
    let settings: Map[Str] = {
      XLD_LINKER: linker,
      XLD_VERIFY: if case.ladder { "1" } else { "" },
      XLD_ARGV_LOG: if log_argv { (results / f"{log_name}.argv").display() } else { "" },
      MACHINE: case.machine,
      EXEC: if mode == "native" { "" } else { f"qemu-{case.machine}" },
    }
    let shell = if case.ladder { "sh" } else { "bash" }
    let script = case.script
    let cap = case_seconds()
    let finished = cd (directory) {
      env (settings) { run.capture --bytes timeout -k 5 $cap $shell $script }?
    }?
    let log = finished.stdout.decode_lossy() + finished.stderr.decode_lossy()
    (results / f"{log_name}.log").write(log)?
    let code = finished.status.exit_code() ?? 255
    let status = if code == 124 or code == 137 {
      "timeout"
    } else if code != 0 {
      "fail"
    } else if !case.ladder and finished.stdout.decode_lossy().trim().ends_with("skipped") {
      "skip"
    } else {
      "pass"
    }
    let detail = if status == "fail" { reason(log) } else { "" }
    Outcome(id: case.id, machine: case.machine, mode: mode, status: status, sha256: digest(case)?, detail: detail)
  }?
}

cli main(linker: Str, out: Path, only: Str = "", list: Str = "", jobs: Int = 0, log_argv = false) {
  let host = host_machine()?
  let results = path.absolute(fp"{out}.d")?
  results.remove()?
  results.mkdir(parents: true)?
  var cases = all_cases(host)?
  if only != "" { cases = cases |> where only in .id }
  if list != "" {
    var wanted: Map[Bool] = {}
    for line in fp"{list}".lines()? { wanted[line] = true }
    cases = cases |> where f"{.id}\t{.machine}" in wanted
  }
  if cases.is_empty() { fail "suite: no case matches" }
  let workers = if jobs > 0 { jobs } else { (run.text getconf _NPROCESSORS_ONLN).trim() as Int }
  let outcomes = cases |> par-map(jobs: workers) { |case| run_case(case, linker, host, results, log_argv)? }
  let rows = [f"{row.id}\t{row.machine}\t{row.mode}\t{row.status}\t{row.sha256}\t{row.detail}" for row in outcomes]
  out.write_atomic("# id\tmachine\tmode\tstatus\tsha256\tdetail\n" + rows.join("\n") + "\n")?
}
