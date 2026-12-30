##! Bald qualification run: measures a list of arms (which may repeat a linker, for A/A controls)
##! on the runtime fixture in paired alternating rounds, with an explicit thread budget and
##! executable output verification. Runs outside the correctness gates.
##! Usage: xsh qualify.xsh -- <x86_64|aarch64> <rounds> <out.tsv> <arms> [threads]
##! arms is a comma list like "mold,bald,xld" or "mold,bald,mold,bald"; repeated tools become
##! distinct arms (mold1, mold2, ...). threads 0 keeps each linker's default; otherwise mold gets
##! --threads=N and bald-elf BALD_THREADS=N; xld has no thread knob and is recorded as serial.

const MOLD = "/opt/donor/mold"
const BALD = "/xld/.work/tmp/bald-elf"
const XSH = "/opt/xsh/xsh"
const XLD = "/xld/src/main.xsh"
const BALD_PIN = "021e02c5dfd30f9225bf32293f0b38f5630bf27a"
const EXPECTED = "runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0\n"

type Entry = {name: Str, bytes: Int, digest: Str}
type Arm = {tool: Str, label: Str}

proc target_name() -> Str { args[0] }
proc round_count() -> Int { args[1] as Int }
proc output_path() -> Path { Path.parse_bytes(bytes.from_text(args[2])) ?? p"bald-qualify.tsv" }
proc arm_spec() -> Str { args[3] }
proc thread_budget() -> Int { if args.len() > 4 { args[4] as Int } else { 0 } }

proc parse_arms(spec: Str) -> List[Arm] {
  var arms: List[Arm] = []
  var seen: Map[Int] = {}
  for item in spec.split(",") {
    let tool = item.trim()
    let n = (seen.get(tool) ?? 0) + 1
    seen[tool] = n
    arms += [Arm(tool: tool, label: f"{tool}{n}")]
  }
  arms
}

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

proc base_env(threads: Int) -> Map[Bytes] {
  var env: Map[Bytes] = {XSH_PREPARED_CACHE: b"off"}
  if threads > 0 { env["BALD_THREADS"] = bytes.from_text(f"{threads}") }
  env
}

proc thread_args(tool: Str, threads: Int) -> List[Str] {
  if threads > 0 and tool == "mold" { ["--thread-count", f"{threads}"] } else { [] }
}

proc measure(arm: Arm, round: Int, argv: List[Str], threads: Int, work: Path, output: Path) -> Result[List[Str]] {
  let label = f"{arm.label}-{round}"
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let target = if arm.tool == "xld" { XSH } else if arm.tool == "bald" { BALD } else { MOLD }
  let words = if arm.tool == "xld" { ["xsh", XLD, "--"] + argv } else if arm.tool == "bald" { ["bald-elf"] + argv } else { ["mold"] + argv }
  var env = base_env(threads)
  if arm.tool == "bald" { env["BALD_CACHE"] = b"0" }
  let full = [words[0]] + thread_args(arm.tool, threads) + words[1..]
  let measured = time.measure(process.command_argv(target, full, cwd: work, env: env, stdout: out_log, stderr: err_log))?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  var bytes_out = 0
  var digest = "-"
  if output.exists() {
    let data = output.read_bytes()?
    bytes_out = data.len()
    digest = hash.sha256(data).hex()
  }
  [f"run\t{target_name()}\t{arm.label}\tround={round}\tload={load_average()}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\toutput_bytes={bytes_out}\tsha256={digest}"]
}

proc check_output(arm: Arm, output: Path, work: Path) -> Result[List[Str]] {
  if !output.exists() { return [f"check\t{target_name()}\t{arm.label}\tverify=missing\tbehavior=missing"] }
  let vout = work / f"verify-{arm.label}.stdout"
  let verr = work / f"verify-{arm.label}.stderr"
  let verified = process.run(process.command_argv(XSH, ["xsh", "/xld/dev/lab/verify.xsh", "--", f"{output}", "--no-relro"], cwd: work, stdout: vout, stderr: verr))?
  let vcode = verified.exit_code() ?? 255
  let bout = work / f"behavior-{arm.label}.stdout"
  let berr = work / f"behavior-{arm.label}.stderr"
  let ran = process.run(process.command_argv(f"{output}", ["runtime-fixture"], cwd: work, stdout: bout, stderr: berr))?
  let rcode = ran.exit_code() ?? 255
  let text = if bout.exists() { bout.read_text()? } else { "" }
  let behavior = if rcode == 0 and text == EXPECTED { "ok" } else { "fail" }
  let verdict = if vcode == 0 { "ok" } else { "fail" }
  [f"check\t{target_name()}\t{arm.label}\tverify={verdict}\tbehavior={behavior}"]
}

proc bald_version(work: Path) -> Str {
  let out_log = work / "bald-version.stdout"
  let err_log = work / "bald-version.stderr"
  let status = process.run(process.command_argv(BALD, ["bald-elf", "--version"], cwd: work, stdout: out_log, stderr: err_log))?
  let code = status.exit_code() ?? 255
  if code != 0 { return f"unreadable(exit={code})" }
  let text = if out_log.exists() { out_log.read_text()? } else { "" }
  text.lines()[0].trim().replace("\t", with: " ")
}

proc main() {
  let target = target_name()
  let rounds = round_count()
  let threads = thread_budget()
  let arms = parse_arms(arm_spec())
  for arm in arms {
    if arm.tool != "mold" and arm.tool != "bald" and arm.tool != "xld" { fail f"qualify: unknown tool {arm.tool}" }
  }
  let needs_bald = [arm for arm in arms if arm.tool == "bald"].len() > 0
  var bald_digest = "-"
  var bald_bytes = 0
  var version = "-"
  if needs_bald {
    if !fp"{BALD}".exists() { fail f"bald-elf is missing at {BALD}; put the musl bald-elf binary there" }
    let bald_data = fp"{BALD}".read_bytes()?
    bald_digest = hash.sha256(bald_data).hex()
    bald_bytes = bald_data.len()
    version = bald_version(p"/xld")
  }
  let entries = read_manifest(manifest_of(target))?
  if entries.is_empty() { fail "manifest has no objects" }
  let objects = fp"{objects_of(target)}"
  let total_bytes = verify_objects(entries, objects)?
  let work = p"/xld/.work/tmp/bald-qualify"
  if work.exists() { work.remove()? }
  work.mkdir(parents: true)?
  let local = p"/tmp/xld-bald-qualify-objects"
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
  let label_spec = [f"{arm.label}={arm.tool}" for arm in arms].join(",")
  var rows: List[Str] = [
    f"# bald-qualify\t{target}\tarms={label_spec}\tbald_pin={BALD_PIN}\tbald_version={version}\tbald_bytes={bald_bytes}\tbald_sha256={bald_digest}\trounds={rounds}\tobjects={entries.len()}\tinput_bytes={total_bytes}\tthreads={threads}\tstart_load={load_average()}",
    "# columns\twall_ms=milliseconds\tuser_ms=milliseconds\tsystem_ms=milliseconds\tmax_rss_bytes=bytes\toutput_bytes=bytes",
  ]
  for round in range(1, rounds + 1) {
    let order = if round % 2 == 1 { arms } else { [arms[arms.len() - 1 - index] for index in range(arms.len())] }
    for arm in order {
      let output = work / f"{arm.label}-{round}.out"
      let argv = common + ["-o", f"{output}"] + inputs
      rows += measure(arm, round, argv, threads, work, output)?
    }
  }
  for arm in arms {
    rows += check_output(arm, work / f"{arm.label}-1.out", work)?
  }
  rows += [f"# end_load\t{load_average()}"]
  output_path().write(rows.join("\n") + "\n")?
}

main()
