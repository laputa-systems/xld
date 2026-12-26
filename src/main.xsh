# The command-line entry point. Exit status 1 is a failed link, with the reason on standard error.
use src.cli.arguments
use src.contracts.failure
use src.elf.names as elfn
use src.io.response_files
use src.link
use src.report.diagnostics

type Failure = {problem: failure.LinkError, color: Bool}

proc report(problem: failure.LinkError, color: Bool) {
  match problem {
    failure.LinkError.Report {lines: lines, ..} => { for line in lines { eprint diagnostics.error(color, line) } }
    failure.LinkError.Io {..} => eprint diagnostics.fatal(color, problem.message)
    else => eprint diagnostics.error(color, problem.message)
  }
}

proc run_command(argv: List[Str]) -> Result[Unit, Failure] {
  let expanded = match response_files.expand_collect(argv) {
    Ok(found) => found
    Err(problem) => { return Err(Failure(problem: problem, color: false)) }
  }
  let action = match arguments.parse(expanded.args) {
    Ok(found) => found
    Err(problem) => { return Err(Failure(problem: problem, color: false)) }
  }
  match action {
    arguments.ShowVersion(announce) => { for line in announce { print $line } }
    arguments.ShowHelp(announce) => { for line in announce { print $line } }
    arguments.Link(wanted, announce) => {
      for line in announce { print $line }
      var effective = wanted
      match env.get("MOLD_REPRO") {
        Ok(value) => { if !value.is_empty() { effective = {...effective, repro: true} } }
        Err(_) => ()
      }
      match link.link(effective, command_line: expanded.args, captured: expanded.captures) {
        Ok(_) => ()
        Err(problem) => { return Err(Failure(problem: problem, color: effective.color_diagnostics)) }
      }
    }
  }
  Ok(())
}

proc main(...argv: List[Bytes]) {
  var decoded: List[Str] = []
  for word in argv { decoded += [elfn.decode(word)] }
  match run_command(decoded) {
    Ok(_) => ()
    Err(failed) => {
      report(failed.problem, failed.color)
      exit 1
    }
  }
}
