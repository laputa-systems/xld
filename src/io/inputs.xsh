##! Reads the inputs of a request in command-line order: files, libraries found by `-L` and `-l`, and the members a thin
##! archive names. Donor: mold elf/reader.rs `find_library`.

use src.archive.reader
use src.contracts.failure
use src.contracts.request
use src.elf.fields
use src.elf.shared as elfshared
use src.io.scripts
use src.resolve.select as selection

## One shared library read as an input, with the command line's path to it. fullpath is false when `-l` found it,
## which changes the name the output uses when the library has no soname. as_needed says whether it was named under
## `--as-needed`, and order is its place among the input files.
export type DynamicInput = {path: Str, library: elfshared.Library, fullpath: Bool = true, as_needed: Bool = false, order: Int = 0}

pure basename(path: Str) -> Str {
  var at = path.byte_len() - 1
  while at >= 0 {
    if path.byte_at(at) == 47 { return path.byte_slice(at + 1) }
    at -= 1
  }
  path
}

## The name an output's DT_NEEDED uses for a library: its soname, else the path given on the command line, else the
## file's name when a library path found it.
export pure needed_name(input: DynamicInput) -> Str {
  let soname = input.library.soname ?? ""
  if soname != "" { return soname }
  if input.fullpath { input.path } else { basename(input.path) }
}

# The reader state that `--whole-archive`, `--as-needed`, `-Bstatic` and `--push-state` change.
type State = {whole: Bool, is_static: Bool, as_needed: Bool = false}

type Walk = {
  state: State,
  saved: List[State],
  in_lib: Bool,
  total: Int,
  sources: List[selection.Source],
  libraries: List[DynamicInput],
  opened: List[Str],
  scripts: Int,
  found: scripts.Contents,
}

## What a read of the inputs gives: the files, the shared libraries, what linker scripts among them carry besides
## files, and the paths of the top-level files opened (`--dependency-file` lists them; archive members are not
## separate files).
export type Loaded = {
  sources: List[selection.Source],
  provides: List[scripts.Provision],
  assignments: List[scripts.Assignment],
  versions: List[scripts.VersionBlock],
  libraries: List[DynamicInput] = [],
  opened: List[Str] = [],
}

# Scripts may name scripts. The donor does not bound that; a script that names itself would never end.
const MAX_SCRIPT_DEPTH = 16
const MAX_SCRIPTS = 4096

# e_type of a shared object.
const ET_DYN = 3

pure not_found(name: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: f"library not found: {name}")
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
      if scripts.present(fp"{path}") { return Ok(path) }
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

# What a file's first bytes say it is. The donor reads a file as a script when its first four bytes are all printable.
enum Kind { Elf, SharedObject, Archive, Text, Bitcode, Unknown }

pure printable(data: Bytes) -> Bool {
  if data.len() < 4 { return false }
  for b in data[0..4] {
    if !((b >= 33 and b <= 126) or b == 32 or b == 10 or b == 9) { return false }
  }
  true
}

pure kind_of(path: Str, data: Bytes) -> Kind {
  if data.starts_with(b"\x7fELF") {
    if data.len() >= 20 {
      match fields.u16(path, data, 16) {
        Ok(value) => { if value == ET_DYN { return SharedObject } }
        Err(_) => ()
      }
    }
    return Elf
  }
  if data.starts_with(b"!<arch>\n") or data.starts_with(b"!<thin>\n") { return Archive }
  if printable(data) { return Text }
  if data.starts_with(b"\xde\xc0\x17\x0b") or data.starts_with(b"BC\xc0\xde") { return Bitcode }
  Unknown
}

# Adds one input file, with the files a thin archive's members name, or the files a linker script names in its place.
proc add_file(walk: Walk, path: Str, wanted: request.Request, depth: Int, fullpath: Bool = true, order: Int = 0) -> Result[Walk, failure.LinkError] {
  var next = walk
  next.opened += [path]
  let data = read_file(path, next, wanted.limits)?
  next.total += data.len()
  match kind_of(path, data) {
    SharedObject => {
      if next.state.is_static {
        return Err(failure.LinkError.Usage(message: f"{path}: attempted static link of a dynamic object"))
      }
      if wanted.output_kind is request.Relocatable or wanted.output_kind is request.StaticPie {
        return Err(failure.LinkError.Unsupported(feature: "shared object as input", message: f"{path}: unsupported: shared object as input"))
      }
      let library = elfshared.parse(path, data, wanted.limits)?
      next.libraries += [DynamicInput(path: path, library: library, fullpath: fullpath, as_needed: next.state.as_needed, order: order)]
      return Ok(next)
    }
    Bitcode => { return Err(failure.LinkError.Unsupported(feature: "LTO object", message: f"{path}: unsupported: LTO object")) }
    Unknown => { return Err(failure.malformed(path, "unknown file type")) }
    Text => { return add_script(next, path, data, wanted, depth, order) }
    else => ()
  }
  var external: Map[Bytes] = {}
  if data.starts_with(b"!<thin>\n") {
    let base = fp"{path}".parent()
    for member in reader.members(path, data)? {
      let at = if member.name.starts_with("/") { fp"{member.name}" } else { base / member.name }
      next.opened += [at.display()]
      let contents = read_file(at.display(), next, wanted.limits)?
      next.total += contents.len()
      external[member.name] = contents
    }
  }
  next.sources += [selection.Source(name: path, data: data, whole: next.state.whole, lazy: next.in_lib, external: external, order: order)]
  Ok(next)
}

# Reads the files a script names where the script stands, and keeps what else it carries.
proc add_script(walk: Walk, path: Str, data: Bytes, wanted: request.Request, depth: Int, order: Int = 0) -> Result[Walk, failure.LinkError] {
  var next = walk
  if depth >= MAX_SCRIPT_DEPTH {
    return Err(failure.LinkError.Limit(limit: "script_depth", message: f"{path}: linker scripts nest deeper than {MAX_SCRIPT_DEPTH}"))
  }
  if next.scripts >= MAX_SCRIPTS {
    return Err(failure.LinkError.Limit(limit: "scripts", message: f"{path}: more than {MAX_SCRIPTS} linker scripts"))
  }
  next.scripts += 1
  let contents = scripts.read(path, data, wanted)?
  next.found.provides += contents.provides
  next.found.assignments += contents.assignments
  next.found.versions += contents.versions
  for named in contents.files {
    match named.target {
      scripts.Opened(file) => next = add_file(next, file, wanted, depth + 1, order: order)?
      scripts.Searched(library) => next = add_file(next, find_library(wanted.library_paths, library, next.state.is_static)?, wanted, depth + 1, order: order)?
    }
  }
  Ok(next)
}

pure change(walk: Walk, state: request.InputState) -> Walk {
  var next = walk
  match state {
    request.WholeArchive(on) => next.state.whole = on
    request.AsNeeded(on) => next.state.as_needed = on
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

## Reads every input in order, as `select.select` takes them, and what linker scripts carry besides files. Groups change
## nothing: selection does not depend on order.
export proc load_all(wanted: request.Request) -> Result[Loaded, failure.LinkError] {
  var walk = Walk(
    state: State(whole: false, is_static: false), saved: [], in_lib: false, total: 0, sources: [], libraries: [], opened: [], scripts: 0,
    found: scripts.Contents(files: [], provides: [], assignments: [], versions: []),
  )
  var order = 0
  for input in wanted.inputs {
    match input {
      request.File(path) => { walk = add_file(walk, path, wanted, 0, order: order)?; order += 1 }
      request.Library(name) => { walk = add_file(walk, find_library(wanted.library_paths, name, walk.state.is_static)?, wanted, 0, fullpath: false, order: order)?; order += 1 }
      request.Script(path) => { walk = add_file(walk, path, wanted, 0, order: order)?; order += 1 }
      request.StartGroup => ()
      request.EndGroup => ()
      request.State(state) => walk = change(walk, state)
    }
  }
  Ok(Loaded(sources: walk.sources, provides: walk.found.provides, assignments: walk.found.assignments, versions: walk.found.versions, libraries: walk.libraries, opened: walk.opened))
}

## Reads every input in order, as `select.select` takes them. What no stage applies yet is refused by name.
export proc load(wanted: request.Request) -> Result[List[selection.Source], failure.LinkError] {
  let loaded = load_all(wanted)?
  refuse_unapplied(loaded)?
  Ok(loaded.sources)
}

## Refuses by name what a script carries besides files and no stage applies yet: VERSION blocks.
export pure refuse_unapplied(loaded: Loaded) -> Result[Unit, failure.LinkError] {
  if !loaded.versions.is_empty() { return Err(failure.unsupported("VERSION in a linker script")) }
  Ok(())
}
