##! Reads inputs and publishes the output.

use src.contracts.failure
use src.contracts.request

## One input file's display name and contents.
export type Loaded = {name: Str, data: Bytes}

## Reads every input in order.
export proc load(wanted: request.Request) -> Result[List[Loaded], failure.LinkError] {
  var loaded: List[Loaded] = []
  var total = 0
  for input in wanted.inputs {
    let name = match input {
      request.File(path) => path
      request.Library(library) => { return Err(failure.unsupported(f"-l{library}")) }
      request.Script(script) => { return Err(failure.unsupported(f"--script {script}")) }
      request.State(request.WholeArchive(true)) => { return Err(failure.unsupported("--whole-archive")) }
      request.State(request.StartLib) => { return Err(failure.unsupported("--start-lib")) }
      else => { continue }
    }
    let data = match fp"{name}".read_bytes() {
      Ok(contents) => contents
      Err(error) => { return Err(failure.LinkError.Io(path: name, message: f"cannot open {name}: {error.message}")) }
    }
    total += data.len()
    if total > wanted.limits.input_bytes {
      return Err(failure.LinkError.Limit(limit: "input_bytes", message: f"inputs exceed {wanted.limits.input_bytes} bytes"))
    }
    loaded += [Loaded(name: name, data: data)]
  }
  Ok(loaded)
}

## Publishes the image with the permission bits mode, replacing the target only once it is complete. Executables are 0o755
## and relocatable objects are 0o644.
export proc publish(output: Str, image: Bytes, mode: Int = 0o755) -> Result[Unit, failure.LinkError] {
  let target = fp"{output}"
  let staged = fs.temp_sibling(target)
  let written = try {
    defer { let _ = staged.remove() }
    staged.write_new(image)?
    staged.chmod(mode)?
    staged.rename(to: target, overwrite: true)?
  }
  match written {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: output, message: f"cannot write {output}: {error.message}"))
  }
}
