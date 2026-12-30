##! Bald evaluation lane: measures mold, bald-elf and optionally xld on the runtime fixture in
##! paired alternating rounds at the same default thread count, with the Bald pin in the header.
##! Runs outside the correctness gates: it reads the fixture, writes only its own TSV and outputs.
##! Usage: xsh repro.xsh -- <x86_64|aarch64> <rounds> <out.tsv> [xld]

const MOLD = "/opt/donor/mold"
const BALD = "/xld/.work/tmp/bald-elf"
const XSH = "/opt/xsh/xsh"
const XLD = "/xld/src/main.xsh"
const BALD_PIN = "021e02c5dfd30f9225bf32293f0b38f5630bf27a"

type Entry = {name: Str, bytes: Int, digest: Str}

proc target_name() -> Str { args[0] }
proc round_count() -> Int { args[1] as Int }
proc output_path() -> Path { Path.parse_bytes(bytes.from_text(args[2])) ?? p"bald-repro.tsv" }
proc with_xld() -> Bool { args.len() > 3 and args[3] == "xld" }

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

proc measure(linker: Str, round: Int, argv: List[Str], work: Path, output: Path, label: Str) -> Result[List[Str]] {
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let target = if linker == "xld" { XSH } else if linker == "bald" { BALD } else { MOLD }
  let words = if linker == "xld" { ["xsh", XLD, "--"] + argv } else if linker == "bald" { ["bald-elf"] + argv } else { ["mold"] + argv }
  var env = base_env()
  if linker == "bald" { env["BALD_CACHE"] = b"0" }
  let measured = time.measure(process.command_argv(target, words, cwd: work, env: env, stdout: out_log, stderr: err_log))?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  var bytes_out = 0
  var digest = "-"
  if output.exists() {
    let data = output.read_bytes()?
    bytes_out = data.len()
    digest = hash.sha256(data).hex()
  }
  [f"run\t{target_name()}\t{linker}\tround={round}\tload={load_average()}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\toutput_bytes={bytes_out}\tsha256={digest}"]
}

proc verify_output(linker: Str, output: Path, work: Path) -> Result[List[Str]] {
  if !output.exists() { return [f"check\t{target_name()}\t{linker}\tverify=missing"] }
  let out_log = work / f"verify-{linker}.stdout"
  let err_log = work / f"verify-{linker}.stderr"
  let status = process.run(process.command_argv(XSH, ["xsh", "/xld/dev/lab/verify.xsh", "--", f"{output}", "--no-relro"], cwd: work, stdout: out_log, stderr: err_log))?
  let code = status.exit_code() ?? 255
  let verdict = if code == 0 { "ok" } else { "fail" }
  [f"check\t{target_name()}\t{linker}\tverify={verdict}"]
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
  if !fp"{BALD}".exists() { fail f"bald-elf is missing at {BALD}; put the binary built from pin {BALD_PIN} there" }
  let bald_data = fp"{BALD}".read_bytes()?
  let bald_digest = hash.sha256(bald_data).hex()
  let bald_bytes = bald_data.len()
  let version = bald_version(p"/xld")
  let entries = read_manifest(manifest_of(target))?
  if entries.is_empty() { fail "manifest has no objects" }
  let objects = fp"{objects_of(target)}"
  let total_bytes = verify_objects(entries, objects)?
  let work = p"/xld/.work/tmp/bald-repro"
  if work.exists() { work.remove()? }
  work.mkdir(parents: true)?
  let local = p"/tmp/xld-bald-fixture-objects"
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
  var linkers = ["mold", "bald"]
  if with_xld() { linkers += ["xld"] }
  var rows: List[Str] = [
    f"# bald-repro\t{target}\tbald_pin={BALD_PIN}\tbald_version={version}\tbald_bytes={bald_bytes}\tbald_sha256={bald_digest}\trounds={rounds}\tobjects={entries.len()}\tinput_bytes={total_bytes}\tthreads=default",
    "# columns\twall_ms=milliseconds\tuser_ms=milliseconds\tsystem_ms=milliseconds\tmax_rss_bytes=bytes\toutput_bytes=bytes",
  ]
  for round in range(1, rounds + 1) {
    let order = if round % 2 == 1 { linkers } else { [linkers[linkers.len() - 1 - index] for index in range(linkers.len())] }
    for linker in order {
      let output = work / f"{linker}-{round}.out"
      let argv = common + ["-o", f"{output}"] + inputs
      rows += measure(linker, round, argv, work, output, f"{linker}-{round}")?
    }
  }
  for linker in linkers {
    rows += verify_output(linker, work / f"{linker}-1.out", work)?
  }
  output_path().write(rows.join("\n") + "\n")?
}

main()
