##! Phase timings for the link pipeline, written when the XLD_TIMING environment variable names a file. Each line is
##! `PHASE\t<name>\t<monotonic_ns>\t<cpu_ticks>\t<rss_kb>\t<hwm_kb>`; CPU ticks and memory come from /proc/self on Linux
##! and are zero elsewhere. Nothing is written, and no link fails, when the variable is unset.

## Where readings and lines go, or null when timing is off.
export type Clock = {path: Str}

pure integer(text: Str) -> Int {
  match text.trim().parse_int() {
    Ok(value) => value,
    Err(_) => 0
  }
}

## The number before `kB` on the `label:` line of `/proc/self/status` text, or 0 when it is absent.
export pure status_kb(status: Str, label: Str) -> Int {
  for line in status.lines() {
    if line.starts_with(label + ":") {
      for field in line.byte_slice(label.byte_len() + 1).split(" ") {
        match field.trim().parse_int() {
          Ok(value) => return value,
          Err(_) => ()
        }
      }
    }
  }
  0
}

## User plus system CPU ticks from a `/proc/self/stat` line, or 0 when it cannot be read.
export pure cpu_ticks(stat: Str) -> Int {
  let close = stat.find(")") ?? -1
  if close < 0 { return 0 }
  let fields = stat.byte_slice(close + 2).split(" ")
  if fields.len() < 13 { return 0 }
  integer(fields[11]) + integer(fields[12])
}

proc current_line(name: Str) -> Str {
  let moment = match time.monotonic() {
    Ok(value) => value,
    Err(_) => 0
  }
  let stat = match fp"/proc/self/stat".read_text() {
    Ok(text) => text,
    Err(_) => ""
  }
  let status = match fp"/proc/self/status".read_text() {
    Ok(text) => text,
    Err(_) => ""
  }
  let rss = status_kb(status, "VmRSS")
  let hwm = status_kb(status, "VmHWM")
  f"PHASE\t{name}\t{moment}\t{cpu_ticks(stat)}\t{rss}\t{hwm}"
}

## Starts timing: truncates the file the XLD_TIMING environment variable names and marks `enter`. Returns null when the
## variable is unset or empty, or when the file cannot be written.
export proc start() -> Clock? {
  let requested = match env.get("XLD_TIMING") {
    Ok(value) => value,
    Err(_) => ""
  }
  if requested.is_empty() { return null }
  let cwd = match fs.cwd() {
    Ok(found) => found.display(),
    Err(_) => "."
  }
  let resolved = if requested.starts_with("/") { requested } else if cwd == "/" { "/" + requested } else { cwd + "/" + requested }
  let line = current_line("enter")
  let written = try { fp"{resolved}".write_atomic(line + "\n")?; Ok(()) }
  match written {
    Ok(_) => Clock(path: resolved),
    Err(_) => null
  }
}

## Adds one mark line to the timing file. Best effort: an unwritable file never fails a link, and a null clock does nothing.
export proc mark(clock: Clock?, name: Str) -> Unit {
  if clock == null { return }
  let path = (clock ?? Clock(path: "")).path
  let line = current_line(name)
  let previous = match fp"{path}".read_text() {
    Ok(text) => text,
    Err(_) => ""
  }
  let _ = try {
    if previous.is_empty() {
      fp"{path}".write_atomic(line + "\n")?
    } else {
      fp"{path}".write_atomic(previous + line + "\n")?
    }
    Ok(())
  }
  ()
}
