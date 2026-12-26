##! Expands `@FILE` arguments with the arguments the file holds.

use src.cli.response
use src.contracts.failure
use src.io.repro
use src.report.diagnostics

# The donor's limit on nested response files.
const MAX_DEPTH = 10

# The text and bytes of a response file, or null when no such file exists.
type Opened = {text: Str, data: Bytes}

proc read_text(path: Str) -> Result[Opened?, failure.LinkError] {
  if path.is_empty() { return Ok(null) }
  let target = fp"{path}"
  let present = match target.exists() {
    Ok(found) => found
    Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {diagnostics.reason(error.message)}")) }
  }
  if !present { return Ok(null) }
  let data = match target.read_bytes() {
    Ok(contents) => contents
    Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {diagnostics.reason(error.message)}")) }
  }
  if data.find(b"\x00") != null { return Err(failure.LinkError.Usage(message: f"{path}: response file contains a NUL byte")) }
  match data.utf8() {
    Ok(text) => Ok(Opened(text: text, data: data))
    Err(_) => Err(failure.LinkError.Usage(message: f"{path}: response file is not valid UTF-8"))
  }
}

## The arguments a response file contributes and the files read to produce them, for `--repro`.
export type Expanded = {args: List[Str], captures: List[repro.Capture]}

# Expands one argument; `active` holds the files being read, to refuse a file that includes itself.
proc expand_one(argument: Str, active: List[Str]) -> Result[Expanded, failure.LinkError] {
  if !argument.starts_with("@") { return Ok(Expanded(args: [argument], captures: [])) }
  let path = argument.byte_slice(1)
  if path in active {
    return Err(failure.LinkError.Usage(message: f"{path}: response file includes itself"))
  }
  if active.len() >= MAX_DEPTH {
    return Err(failure.LinkError.Usage(message: f"{path}: response file nesting too deep"))
  }
  guard let opened = read_text(path)? else { return Ok(Expanded(args: [argument], captures: [])) }
  let tokens = match response.split(opened.text) {
    Ok(found) => found
    Err(problem) => { return Err(failure.LinkError.Usage(message: f"{path}: {problem.message}")) }
  }
  let inner = active + [path]
  var expanded: List[Str] = []
  var captures: List[repro.Capture] = [repro.Capture(name: path, data: opened.data)]
  for token in tokens {
    let one = expand_one(token, inner)?
    expanded += one.args
    captures += one.captures
  }
  Ok(Expanded(args: expanded, captures: captures))
}

## Replaces each `@FILE` argument by the arguments in the file, nested files included, and returns the files read.
## An argument whose file does not exist stays as it is. A file that includes itself, directly or not, is refused.
export proc expand_collect(argv: List[Str]) -> Result[Expanded, failure.LinkError] {
  var expanded: List[Str] = []
  var captures: List[repro.Capture] = []
  for argument in argv {
    let one = expand_one(argument, [])?
    expanded += one.args
    captures += one.captures
  }
  Ok(Expanded(args: expanded, captures: captures))
}

## Replaces each `@FILE` argument by the arguments in the file, nested files included. An argument whose file does
## not exist stays as it is. A file that includes itself, directly or not, is refused.
export proc expand(argv: List[Str]) -> Result[List[Str], failure.LinkError] {
  Ok(expand_collect(argv)?.args)
}
