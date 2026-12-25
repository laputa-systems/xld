##! Reads the inputs of a request in command-line order: files, libraries found by `-L` and `-l`, and the members a thin
##! archive names. Donor: mold elf/reader.rs `find_library`.

use src.archive.reader
use src.contracts.failure
use src.contracts.request
use src.resolve.select as selection

# The reader state that `--whole-archive`, `-Bstatic` and `--push-state` change.
# `--as-needed` is not kept: it matters only to shared objects, which xld refuses.
type State = {whole: Bool, is_static: Bool}

type Walk = {state: State, saved: List[State], in_lib: Bool, total: Int, sources: List[selection.Source]}

pure not_found(name: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: f"library not found: {name}")
}

# Whether a file is there. A directory is not a library.
proc present(path: Path) -> Bool {
  path.is_file() ?? false
}

## The file `-lNAME` names: `libNAME.so` then `libNAME.a` in each directory, only `libNAME.a` when linking statically,
## and for `-l:NAME` exactly NAME.
export proc find_library(directories: List[Str], name: Str, is_static: Bool) -> Result[Str, failure.LinkError] {
  var wanted: List[Str] = []
  if name.starts_with(":") {
    var exact = name.byte_slice(1)
    if exact.starts_with("/") { exact = exact.byte_slice(1) }
    wanted = [exact]
  } else if is_static {
    wanted = [f"lib{name}.a"]
  } else {
    wanted = [f"lib{name}.so", f"lib{name}.a"]
  }
  for directory in directories {
    for file in wanted {
      let path = if directory.is_empty() { file } else { f"{directory}/{file}" }
      if present(fp"{path}") { return Ok(path) }
    }
  }
  Err(not_found(name))
}

proc read_file(path: Str, walk: Walk, limits: request.Limits) -> Result[Bytes, failure.LinkError] {
  match fp"{path}".read_bytes() {
    Ok(data) => {
      if walk.total + data.len() > limits.input_bytes {
        return Err(failure.LinkError.Limit(limit: "input_bytes", message: f"inputs exceed {limits.input_bytes} bytes"))
      }
      Ok(data)
    }
    Err(error) => Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}"))
  }
}

# Adds one input file, with the files a thin archive's members name.
proc add_file(walk: Walk, path: Str, searched: Bool, limits: request.Limits) -> Result[Walk, failure.LinkError] {
  var next = walk
  let data = read_file(path, next, limits)?
  next.total += data.len()
  var external: Map[Bytes] = {}
  if data.starts_with(b"!<thin>\n") {
    let base = fp"{path}".parent()
    for member in reader.members(path, data)? {
      let at = if member.name.starts_with("/") { fp"{member.name}" } else { base / member.name }
      let contents = read_file(at.display(), next, limits)?
      next.total += contents.len()
      external[member.name] = contents
    }
  } else if searched and !data.starts_with(b"!<arch>\n") and !data.starts_with(b"\x7fELF") {
    return Err(failure.unsupported(f"{path}: linker script as a library"))
  }
  next.sources += [selection.Source(name: path, data: data, whole: next.state.whole, lazy: next.in_lib, external: external)]
  Ok(next)
}

pure change(walk: Walk, state: request.InputState) -> Walk {
  var next = walk
  match state {
    request.WholeArchive(on) => next.state.whole = on
    request.AsNeeded(_) => ()
    request.StaticLinking(on) => next.state.is_static = on
    request.PushState => next.saved += [walk.state]
    request.PopState => {
      if !walk.saved.is_empty() {
        next.state = walk.saved[walk.saved.len() - 1]
        next.saved = walk.saved[0..walk.saved.len() - 1]
      }
    }
    request.StartLib => next.in_lib = true
    request.EndLib => next.in_lib = false
  }
  next
}

## Reads every input in order, as `select.select` takes them. Groups change nothing: selection does not depend on order.
export proc load(wanted: request.Request) -> Result[List[selection.Source], failure.LinkError] {
  var walk = Walk(state: State(whole: false, is_static: false), saved: [], in_lib: false, total: 0, sources: [])
  for input in wanted.inputs {
    match input {
      request.File(path) => walk = add_file(walk, path, false, wanted.limits)?
      request.Library(name) => walk = add_file(walk, find_library(wanted.library_paths, name, walk.state.is_static)?, true, wanted.limits)?
      request.Script(path) => { return Err(failure.unsupported(f"-T {path}")) }
      request.StartGroup => ()
      request.EndGroup => ()
      request.State(state) => walk = change(walk, state)
    }
  }
  Ok(walk.sources)
}
