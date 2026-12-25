# The command-line entry point. Exit status 1 is a failed link, with the reason on standard error.
use src.cli.arguments
use src.contracts.failure
use src.io.response_files
use src.link

proc run_command(argv: List[Str]) -> Result[Unit, failure.LinkError] {
  match arguments.parse(response_files.expand(argv)?)? {
    arguments.ShowVersion => print "xld 0.0.0 (experimental; compatible with GNU ld options it does not refuse)"
    arguments.Link(wanted) => link.link(wanted)?
  }
  Ok(())
}

if let Err(problem) = run_command(args) {
  match problem {
    failure.LinkError.Report {lines: lines, ..} => { for line in lines { eprint f"xld: error: {line}" } }
    else => eprint f"xld: error: {problem.message}"
  }
  exit 1
}
