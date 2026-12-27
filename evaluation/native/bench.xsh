##! Bounded native-execution experiment: measures the same runtime-fixture link with the interpreter
##! and with the native-program executable built from the xld coverage run, alternating rounds.
##! Runs outside the correctness gates.
##! Usage: xsh bench.xsh -- <x86_64|aarch64> <rounds> <out.tsv> <native-binary> <interpreter-xsh> [xld-script]

const XSH = "/opt/xsh/xsh"
const EXPECTED = "runtime-fixture codecs=gzip,bzip2,xz,lzma,zstd detected=zstd suffix=zstd index=107 missing=0\n"

type Entry = {name: Str, bytes: Int, digest: Str}

proc target_name() -> Str { args[0] }
proc round_count() -> Int { args[1] as Int }
proc output_path() -> Path { Path.parse_bytes(bytes.from_text(args[2])) ?? p"native-bench.tsv" }
proc native_binary() -> Str { args[3] }
proc interpreter() -> Str { args[4] }
proc xld_script() -> Str { if args.len() > 5 { args[5] } else { "/xld/src/main.xsh" } }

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

proc measure(engine: Str, round: Int, argv: List[Str], work: Path, output: Path) -> Result[List[Str]] {
  let label = f"{engine}-{round}"
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  let target = if engine == "native" { native_binary() } else { interpreter() }
  let words = if engine == "native" { ["xld-native", "--"] + argv } else { ["xsh", xld_script(), "--"] + argv }
  let measured = time.measure(process.command_argv(target, words, cwd: work, env: base_env(), stdout: out_log, stderr: err_log))?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  var bytes_out = 0
  var digest = "-"
  if output.exists() {
    let data = output.read_bytes()?
    bytes_out = data.len()
    digest = hash.sha256(data).hex()
  }
  [f"run\t{target_name()}\t{engine}\tround={round}\tload={load_average()}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\toutput_bytes={bytes_out}\tsha256={digest}"]
}

proc main() {
  let target = target_name()
  let rounds = round_count()
  let entries = read_manifest(manifest_of(target))?
  let objects = fp"{objects_of(target)}"
  let work = p"/xld/.work/tmp/native-bench"
  if work.exists() { work.remove()? }
  work.mkdir(parents: true)?
  let local = p"/tmp/xld-native-bench-objects"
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
    f"# native-bench\t{target}\trounds={rounds}\tobjects={entries.len()}\tstart_load={load_average()}",
    "# columns\twall_ms=milliseconds\tuser_ms=milliseconds\tsystem_ms=milliseconds\tmax_rss_bytes=bytes\toutput_bytes=bytes",
  ]
  for round in range(1, rounds + 1) {
    let order = if round % 2 == 1 { ["interpreter", "native"] } else { ["native", "interpreter"] }
    for engine in order {
      let output = work / f"{engine}-{round}.out"
      let argv = common + ["-o", f"{output}"] + inputs
      rows += measure(engine, round, argv, work, output)?
    }
  }
  rows += [f"# end_load\t{load_average()}"]
  output_path().write(rows.join("\n") + "\n")?
}

main()
