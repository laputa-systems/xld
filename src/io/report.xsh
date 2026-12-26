##! Writes the reports that options ask for, to standard output or to a file.

use src.contracts.failure
use src.contracts.request
use src.io.host_paths
use src.resolve.icf
use src.report.diagnostics

## Writes what `--print-gc-sections` reports: a line for each discarded section, then the donor's summary line.
## The file `-` is standard output, as in the donor.
export proc gc_sections(target: request.ReportTo, removed: List[Str]) -> Result[Unit, failure.LinkError] {
  var lines = [f"removing unused section {section}" for section in removed]
  lines += ["GC saved 0 bytes"]
  let text = lines.join("\n")
  match target {
    request.ToStdout => print (text)
    request.ToFile(path) => {
      if path == "-" {
        print (text)
      } else {
        match host_paths.host(path).write_atomic(text + "\n") {
          Ok(_) => ()
          Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot write {path}: {error.message}")) }
        }
      }
    }
  }
  Ok(())
}

## Writes what `--print-icf-sections` reports: each kept leader and the identical sections folded into it, then the
## donor's summary line.
export proc icf_sections(target: request.ReportTo, groups: List[icf.Group]) -> Result[Unit, failure.LinkError] {
  var lines: List[Str] = []
  var saved = 0
  for group in groups {
    lines += [f"selected section {group.leader}"]
    for member in group.members {
      lines += [f"  removing identical section {member}"]
    }
    saved += group.saved
  }
  lines += [f"ICF saved {saved} bytes"]
  let text = lines.join("\n")
  match target {
    request.ToStdout => print (text)
    request.ToFile(path) => {
      if path == "-" {
        print (text)
      } else {
        match host_paths.host(path).write_atomic(text + "\n") {
          Ok(_) => ()
          Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot write {path}: {error.message}")) }
        }
      }
    }
  }
  Ok(())
}

## Writes text as a report, followed by a line ending. The file `-` is standard output, as in the donor.
## `option` names the option in a fatal open failure, as the donor words it.
export proc publish_text(target: request.ReportTo, text: Str, option: Str = "") -> Result[Unit, failure.LinkError] {
  match target {
    request.ToStdout => print (text)
    request.ToFile(path) => {
      if path == "-" {
        print (text)
      } else {
        let prefix = if option.is_empty() { "" } else { f"{option}: " }
        match host_paths.host(path).write_atomic(text + "\n") {
          Ok(_) => ()
          Err(error) => {
            return Err(failure.LinkError.Io(path: path, message: f"{prefix}cannot open {path}: {diagnostics.reason(error.message)}"))
          }
        }
      }
    }
  }
  Ok(())
}
