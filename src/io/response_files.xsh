##! Expands `@FILE` arguments with the arguments the file holds.

use src.cli.response
use src.contracts.failure

# The donor's limit on nested response files.
const MAX_DEPTH = 10

# The text of the response file, or null when no such file exists.
proc read_text(path: Str) -> Result[Str?, failure.LinkError] {
  if path.is_empty() { return Ok(null) }
  let target = fp"{path}"
  let present = match target.exists() {
    Ok(found) => found
    Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}")) }
  }
  if !present { return Ok(null) }
  let data = match target.read_bytes() {
    Ok(contents) => contents
    Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}")) }
  }
  if data.find(b"\x00") != null { return Err(failure.LinkError.Usage(message: f"{path}: response file contains a NUL byte")) }
  match data.utf8() {
    Ok(text) => Ok(text)
    Err(_) => Err(failure.LinkError.Usage(message: f"{path}: response file is not valid UTF-8"))
  }
}

# Expands one argument; `active` holds the files being read, to refuse a file that includes itself.
proc expand_one(argument: Str, active: List[Str]) -> Result[List[Str], failure.LinkError] {
  if !argument.starts_with("@") { return Ok([argument]) }
  let path = argument.byte_slice(1)
  if path in active {
    return Err(failure.LinkError.Usage(message: f"{path}: response file includes itself"))
  }
  if active.len() >= MAX_DEPTH {
    return Err(failure.LinkError.Usage(message: f"{path}: response file nesting too deep"))
  }
  guard let text = read_text(path)? else { return Ok([argument]) }
  let tokens = match response.split(text) {
    Ok(found) => found
    Err(problem) => { return Err(failure.LinkError.Usage(message: f"{path}: {problem.message}")) }
  }
  let inner = active + [path]
  var expanded: List[Str] = []
  for token in tokens { expanded += expand_one(token, inner)? }
  Ok(expanded)
}

## Replaces each `@FILE` argument by the arguments in the file, nested files included. An argument whose file does
## not exist stays as it is. A file that includes itself, directly or not, is refused.
export proc expand(argv: List[Str]) -> Result[List[Str], failure.LinkError] {
  var expanded: List[Str] = []
  for argument in argv { expanded += expand_one(argument, [])? }
  Ok(expanded)
}
