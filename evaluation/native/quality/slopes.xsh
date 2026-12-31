##! Larger-count slope runner for the native code-quality lane: the fixed-count ratchet totals
##! include the interpreted main (setup) of the native-program, which dominates the small
##! kernels; at a larger count the measured user time is compute-bound. Runs alternating rounds
##! of the baseline native-program, the candidate native-program (both built from kernels.xsh)
##! and the Rust parity binary on the same kernel and count, recording wall/user/system time
##! and the printed checksum (which must agree). Runs outside the correctness gates.
##! Usage: xsh slopes.xsh -- <kernel> <count> <rounds> <out.tsv> <base-native> <candidate-native> <rust-binary>

proc kernel_name() -> Str { args[0] }
proc count_arg() -> Str { args[1] }
proc round_count() -> Int { args[2] as Int }
proc output_path() -> Path { Path.parse_bytes(bytes.from_text(args[3])) ?? p"slopes.tsv" }
proc base_binary() -> Str { args[4] }
proc candidate_binary() -> Str { args[5] }
proc rust_binary() -> Str { args[6] }

proc load_average() -> Str {
  match fp"/proc/loadavg".read_text() {
    Ok(text) => text.split(" ")[0],
    Err(_) => "unknown"
  }
}

proc base_env() -> Map[Bytes] {
  var env: Map[Bytes] = {}
  env
}

proc measure(engine: Str, round: Int, work: Path) -> Result[List[Str]] {
  let label = f"{engine}-{round}"
  let out_log = work / f"{label}.stdout"
  let err_log = work / f"{label}.stderr"
  var target = rust_binary()
  var words = ["rust", kernel_name(), count_arg()]
  if engine == "base-native" {
    target = base_binary()
    words = ["native", kernel_name(), count_arg()]
  } else if engine == "candidate-native" {
    target = candidate_binary()
    words = ["native", kernel_name(), count_arg()]
  }
  let measured = time.measure(process.command_argv(target, words, cwd: work, env: base_env(), stdout: out_log, stderr: err_log))?
  let code = measured.status.exit_code() ?? 255
  let usage = measured.status.usage()?
  let printed = match out_log.read_text() {
    Ok(text) => text.trim(),
    Err(_) => "-"
  }
  [f"slope\t{kernel_name()}\t{count_arg()}\t{engine}\tround={round}\tload={load_average()}\texit={code}\twall_ms={measured.wall_ns / 1000000}\tuser_ms={measured.user_ns / 1000000}\tsystem_ms={measured.system_ns / 1000000}\tmax_rss_bytes={usage.max_rss_bytes}\tvalue={printed}"]
}

proc main() {
  let rounds = round_count()
  let work = p"/xld/.work/tmp/native-quality-slopes-work"
  if work.exists() { work.remove()? }
  work.mkdir(parents: true)?
  var rows: List[Str] = [
    f"# native-quality-slopes\t{kernel_name()}\tcount={count_arg()}\trounds={rounds}\tstart_load={load_average()}",
    "# columns\twall_ms=milliseconds\tuser_ms=milliseconds\tsystem_ms=milliseconds\tmax_rss_bytes=bytes\tvalue=printed checksum",
  ]
  for round in range(1, rounds + 1) {
    let order = if round % 2 == 1 { ["base-native", "candidate-native", "rust"] } else { ["rust", "candidate-native", "base-native"] }
    for engine in order {
      rows += measure(engine, round, work)?
    }
  }
  rows += [f"# end_load\t{load_average()}"]
  output_path().write(rows.join("\n") + "\n")?
}

main()
