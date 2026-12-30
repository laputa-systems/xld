##! Links the captured XSH runtime object closure with mold and xld in the lab, measures both,
##! checks ELF semantics and runtime behavior, and prints one TSV row per linker.
##! Usage: xsh run.xsh -- [aarch64|x86_64] (inside the lab; default aarch64)

proc fixture_target() -> Str {
  if args.is_empty() { "aarch64" } else { args[0] }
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

const MOLD = "/opt/donor/mold"
const XSH = "/opt/xsh/xsh"
const XLD = "/xld/src/main.xsh"

type Entry = {name: Str, bytes: Int, digest: Str}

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

proc verify_objects(entries: List[Entry], objects: Str) -> Result[Int] {
  var total = 0
  for entry in entries {
    let path = fp"{objects}/{entry.name}"
    let data = path.read_bytes()?
    let digest = hash.sha256(data).hex()
    if data.len() != entry.bytes { fail f"objects: {entry.name} is {data.len()} bytes, manifest says {entry.bytes}" }
    if digest != entry.digest { fail f"objects: {entry.name} digest {digest}, manifest says {entry.digest}" }
    total += data.len()
  }
  total
}

type Measurement = {
  linker: Str,
  exit_code: Int,
  wall_ms: Int,
  user_ms: Int,
  system_ms: Int,
  max_rss_bytes: Int,
  output_bytes: Int,
  output_sha256: Str,
}

proc measure_link(linker: Str, argv: List[Str], work: Path, output: Path) -> Result[Measurement] {
  let out_log = work / f"{linker}.stdout"
  let err_log = work / f"{linker}.stderr"
  let target = if linker == "xld" { XSH } else { MOLD }
  let args = if linker == "xld" { ["xsh", XLD, "--"] + argv } else { ["mold"] + argv }
  let command = process.command_argv(target, args, cwd: work, stdout: out_log, stderr: err_log)
  let measured = time.measure(command)?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  var bytes = 0
  var digest = ""
  if output.exists() {
    let data = output.read_bytes()?
    bytes = data.len()
    digest = hash.sha256(data).hex()
  }
  Measurement(
    linker: linker,
    exit_code: code,
    wall_ms: measured.wall_ns / 1000000,
    user_ms: measured.user_ns / 1000000,
    system_ms: measured.system_ns / 1000000,
    max_rss_bytes: usage.max_rss_bytes,
    output_bytes: bytes,
    output_sha256: digest,
  )
}

type CommandResult = {code: Int, stdout: Str, stderr: Str}

const EXPECTED = "runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0\n"

proc run_command(target: Str, argv: List[Str], work: Path, label: Str) -> Result[CommandResult] {
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let status = process.run(process.command_argv(target, argv, cwd: work, stdout: out_log, stderr: err_log))?
  let code = status.exit_code() ?? 255
  let out = if out_log.exists() { out_log.read_text()? } else { "" }
  let err = if err_log.exists() { err_log.read_text()? } else { "" }
  {code: code, stdout: out, stderr: err}
}

proc check_linker(label: Str, output: Path, work: Path) -> Result[Unit] {
  let verified = run_command(XSH, ["xsh", "/xld/dev/lab/verify.xsh", "--", f"{output}", "--no-relro"], work, f"{label}_verify")
  if verified.code != 0 { fail f"{label}: verify failed: {verified.stderr}" }
  ()
}

proc check_behavior(label: Str, output: Path, work: Path) -> Result[CommandResult] {
  let outcome = run_command(f"{output}", ["runtime-fixture"], work, f"{label}_run")?
  if outcome.code != 0 { fail f"{label}: run exited {outcome.code}: {outcome.stderr}" }
  if outcome.stdout != EXPECTED { fail f"{label}: printed {outcome.stdout}" }
  outcome
}

proc main() {
  let target = fixture_target()
  let manifest = manifest_of(target)
  let objects = objects_of(target)
  let sysroot = sysroot_of(target)
  let entries = read_manifest(manifest)?
  if entries.is_empty() { fail "manifest has no objects" }
  let total_input_bytes = verify_objects(entries, objects)?
  let work = p"/xld/.work/tmp/runtime-fixture/run"
  work.remove()?
  work.mkdir(parents: true)?
  var object_args: List[Str] = []
  for entry in entries { object_args += [f"{objects}/{entry.name}"] }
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
  let mold_out = work / "mold.out"
  let xld_out = work / "xld.out"
  let mold = measure_link("mold", common + ["-o", f"{mold_out}"] + inputs, work, mold_out)?
  if mold.exit_code != 0 { fail f"mold failed with {mold.exit_code}: {(work / "mold.stderr").read_text()?}" }
  print f"link\t{mold.linker}\texit={mold.exit_code}\twall_ms={mold.wall_ms}\tuser_ms={mold.user_ms}\tsystem_ms={mold.system_ms}\tmax_rss_bytes={mold.max_rss_bytes}\toutput_bytes={mold.output_bytes}\tsha256={mold.output_sha256}"
  let xld = measure_link("xld", common + ["-o", f"{xld_out}"] + inputs, work, xld_out)?
  if xld.exit_code != 0 { fail f"xld failed with {xld.exit_code}: {(work / "xld.stderr").read_text()?}" }
  print f"link\t{xld.linker}\texit={xld.exit_code}\twall_ms={xld.wall_ms}\tuser_ms={xld.user_ms}\tsystem_ms={xld.system_ms}\tmax_rss_bytes={xld.max_rss_bytes}\toutput_bytes={xld.output_bytes}\tsha256={xld.output_sha256}"
  print f"inputs\tobjects={entries.len()}\tbytes={total_input_bytes}"
  check_linker("mold", mold_out, work)?
  check_linker("xld", xld_out, work)?
  let compared = run_command(XSH, ["xsh", "/xld/dev/runtime-fixture/compare.xsh", "--", f"{mold_out}", f"{xld_out}", target], work, "compare")?
  if compared.code != 0 { fail f"semantic comparison failed: {compared.stderr}" }
  print f"compare\t{compared.stdout.trim()}"
  let reference_behavior = check_behavior("mold", mold_out, work)?
  let candidate_behavior = check_behavior("xld", xld_out, work)?
  if reference_behavior.stdout != candidate_behavior.stdout { fail "run stdout differs" }
  print f"behavior\tstatus=match\texit={candidate_behavior.code}\tstdout={candidate_behavior.stdout.trim()}"
}

main()
