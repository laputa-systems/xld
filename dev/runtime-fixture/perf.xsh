##! Measures the runtime fixture with mold and xld in alternating paired rounds, recording total time,
##! peak RSS, output identity, XLD_TIMING phase lines and xsht runtime-stats allocation counters, and
##! checks ELF semantics and runtime behavior once per linker.
##! Usage: xsh perf.xsh -- <aarch64|x86_64> <rounds> <out.tsv> (inside the lab)

const MOLD = "/opt/donor/mold"
const XSH = "/opt/xsh/xsh"
const XSHT = "/opt/xsh/xsht"
const XLD = "/xld/src/main.xsh"
const EXPECTED = "runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0\n"

type Entry = {name: Str, bytes: Int, digest: Str}
type Counters = {alloc_count: Int, alloc_bytes: Int, peak_bytes: Int}
type StatsReport = {construction: Counters, execution: Counters, controller: Counters}

proc fixture_target() -> Str { args[0] }
proc fixture_rounds() -> Int { args[1] as Int }
proc output_path() -> Path { Path.parse_bytes(bytes.from_text(args[2])) ?? p"perf.tsv" }

pure manifest_of(target: Str) -> Str {
  if target == "x86_64" { "/xld/dev/runtime-fixture/inputs.x86_64.tsv" } else { "/xld/dev/runtime-fixture/inputs.tsv" }
}

pure objects_of(target: Str) -> Str {
  if target == "x86_64" { "/xld/.work/tmp/runtime-fixture/objects-x86_64" } else { "/xld/.work/tmp/runtime-fixture/objects-aarch64" }
}

pure sysroot_of(target: Str) -> Str {
  if target == "x86_64" { "/opt/sysroot/x86_64" } else { "/opt/sysroot/aarch64" }
}

pure machine_flag(target: Str) -> Str {
  if target == "x86_64" { "elf_x86_64" } else { "aarch64linux" }
}

proc read_manifest(manifest: Str) -> Result[List[Entry]] {
  var entries: List[Entry] = []
  for line in fp"{manifest}".lines()? {
    if line.is_empty() or line.starts_with("#") { continue }
    let fields = line.split("\t")
    if fields.len() < 4 or fields[0] != "obj" { fail f"manifest: bad line: {line}" }
    entries += [Entry(name: fields[1], bytes: fields[2] as Int, digest: fields[3])]
  }
  entries
}

proc verify_objects(entries: List[Entry], objects: Path) -> Result[Int] {
  var total = 0
  for entry in entries {
    let path = objects / entry.name
    let data = path.read_bytes()?
    let digest = hash.sha256(data).hex()
    if data.len() != entry.bytes { fail f"objects: {entry.name} is {data.len()} bytes, manifest says {entry.bytes}" }
    if digest != entry.digest { fail f"objects: {entry.name} digest {digest}, manifest says {entry.digest}" }
    total += data.len()
  }
  total
}

proc load_average() -> Str {
  match fp"/proc/loadavg".read_text() {
    Ok(text) => text.split(" ")[0],
    Err(_) => "unknown"
  }
}

proc base_env() -> Map[Bytes] {
  var env: Map[Bytes] = {XSH_PREPARED_CACHE: b"off"}
  env
}

proc measure_link(linker: Str, round: Int, argv: List[Str], work: Path, output: Path, label: Str, timing: Path?) -> Result[List[Str]] {
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let target = if linker == "xld" { XSH } else { MOLD }
  let words = if linker == "xld" { ["xsh", XLD, "--"] + argv } else { ["mold"] + argv }
  var env = base_env()
  if timing != null { env["XLD_TIMING"] = bytes.from_text((timing ?? p"timing.tsv").display()) }
  let measured = time.measure(process.command_argv(target, words, cwd: work, env: env, stdout: out_log, stderr: err_log))?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  var bytes_out = 0
  var digest = ""
  if output.exists() {
    let data = output.read_bytes()?
    bytes_out = data.len()
    digest = hash.sha256(data).hex()
  }
  var rows: List[Str] = []
  rows += [f"run\t{fixture_target()}\t{linker}\tround={round}\tload={load_average()}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\toutput_bytes={bytes_out}\tsha256={digest}"]
  if timing != null {
    let path = timing ?? p""
    if path.exists() {
      for line in path.read_text()?.lines() {
        let fields = line.split("\t")
        if fields.len() >= 6 and fields[0] == "PHASE" {
          rows += [f"phase\t{fixture_target()}\tround={round}\t{fields[1]}\t{fields[2]}\t{fields[3]}\t{fields[4]}\t{fields[5]}"]
        }
      }
    }
  }
  rows
}

proc run_stats(target: Str, argv: List[Str], work: Path) -> Result[List[Str]] {
  let out_log = work / "stats.stdout"
  let err_log = work / "stats.stderr"
  let output = work / "stats.out"
  let report = work / "stats.json"
  let words = ["xsht", "runtime-stats", "--json", f"{report}", XLD, "--"] + argv
  let measured = time.measure(process.command_argv(XSHT, words, cwd: work, env: base_env(), stdout: out_log, stderr: err_log))?
  let usage = measured.status.usage()?
  let text = report.read_text()?
  let decoded = json.decode(text)?.require(StatsReport)?
  let c = decoded.construction
  let e = decoded.execution
  let k = decoded.controller
  let code = measured.status.exit_code() ?? 255
  let bytes_out = if output.exists() { output.read_bytes()?.len() } else { 0 }
  [f"stats\t{target}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\toutput_bytes={bytes_out}\tconstruct_alloc_count={c.alloc_count}\tconstruct_alloc_bytes={c.alloc_bytes}\tconstruct_peak_bytes={c.peak_bytes}\tcontroller_alloc_count={k.alloc_count}\tcontroller_alloc_bytes={k.alloc_bytes}\texec_alloc_count={e.alloc_count}\texec_alloc_bytes={e.alloc_bytes}\texec_peak_bytes={e.peak_bytes}"]
}

type CommandResult = {code: Int, stdout: Str, stderr: Str}

proc run_command(target: Str, argv: List[Str], work: Path, label: Str) -> Result[CommandResult] {
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let status = process.run(process.command_argv(target, argv, cwd: work, stdout: out_log, stderr: err_log))?
  let code = status.exit_code() ?? 255
  let out = if out_log.exists() { out_log.read_text()? } else { "" }
  let err = if err_log.exists() { err_log.read_text()? } else { "" }
  {code: code, stdout: out, stderr: err}
}

proc check_linker(target: Str, label: Str, output: Path, work: Path) -> Result[List[Str]] {
  let verified = run_command(XSH, ["xsh", "/xld/dev/lab/verify.xsh", "--", f"{output}", "--no-relro"], work, f"{label}_verify")?
  if verified.code != 0 { fail f"{label}: verify failed: {verified.stderr}" }
  let outcome = run_command(f"{output}", ["runtime-fixture"], work, f"{label}_run")?
  if outcome.code != 0 { fail f"{label}: run exited {outcome.code}: {outcome.stderr}" }
  if outcome.stdout != EXPECTED { fail f"{label}: printed {outcome.stdout}" }
  [f"check\t{target}\tverify=ok\tbehavior=ok"]
}

proc main() {
  let target = fixture_target()
  let rounds = fixture_rounds()
  let out_path = output_path()
  let entries = read_manifest(manifest_of(target))?
  if entries.is_empty() { fail "manifest has no objects" }
  let objects = fp"{objects_of(target)}"
  let total_bytes = verify_objects(entries, objects)?
  let work = p"/xld/.work/tmp/runtime-fixture/perf"
  if work.exists() { work.remove()? }
  work.mkdir(parents: true)?
  let local = p"/tmp/xld-fixture-objects"
  let _ = fs.copy_tree(objects, local, parents: true, overwrite: true)?
  var object_args: List[Str] = []
  for entry in entries { object_args += [f"{local}/{entry.name}"] }
  let sysroot = sysroot_of(target)
  let common: List[Str] = [
    "-m", machine_flag(target),
    "-static",
    "-e", "_start",
    "--gc-sections",
    "-z", "norelro",
    "--defsym=__isoc23_sscanf=sscanf",
    "--defsym=__isoc23_strtol=strtol",
  ]
  let inputs: List[Str] = [
    f"{sysroot}/usr/lib/crt1.o",
    f"{sysroot}/usr/lib/crti.o",
  ] + object_args + [
    "--start-group",
    f"{sysroot}/usr/lib/libc.a",
    f"{sysroot}/gcc/libgcc.a",
    "--end-group",
    f"{sysroot}/usr/lib/crtn.o",
  ]
  var rows: List[Str] = [
    f"# perf\t{target}\trounds={rounds}\tobjects={entries.len()}\tinput_bytes={total_bytes}",
    f"# columns\twall_ms=milliseconds\tuser_ms=milliseconds\tsystem_ms=milliseconds\tmax_rss_bytes=bytes\toutput_bytes=bytes",
  ]
  for round in range(1, rounds + 1) {
    let order = if round % 2 == 1 { ["mold", "xld"] } else { ["xld", "mold"] }
    for linker in order {
      let output = work / f"{linker}-{round}.out"
      let timing: Path? = if linker == "xld" { work / f"timing-{round}.tsv" } else { null }
      let argv = common + ["-o", f"{output}"] + inputs
      rows += measure_link(linker, round, argv, work, output, f"{linker}-{round}", timing)?
    }
  }
  rows += run_stats(target, common + ["-o", f"{work / "stats.out"}"] + inputs, work)?
  rows += check_linker(target, "mold", work / "mold-1.out", work)?
  rows += check_linker(target, "xld", work / "xld-1.out", work)?
  let compared = run_command(XSH, ["xsh", "/xld/dev/runtime-fixture/compare.xsh", "--", f"{work / "mold-1.out"}", f"{work / "xld-1.out"}", target], work, "compare")?
  if compared.code != 0 { fail f"semantic comparison failed: {compared.stderr}" }
  rows += [f"check\t{target}\tcompare=ok\t{compared.stdout.trim()}"]
  out_path.write(rows.join("\n") + "\n")?
}

main()
