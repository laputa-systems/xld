##! Publishes the output. The inputs are read by `src/io/inputs.xsh`.

use src.contracts.failure
use src.io.entropy
use src.io.host_paths
use src.report.diagnostics

# The staging path the donor's output writer uses: `.<name>.<pid>` beside the output.
proc staged_path(target: Str) -> Result[Str, failure.LinkError] {
  let parent = host_paths.parent(target)
  let dir = if parent.is_empty() { "." } else { parent }
  let drawn = entropy.secure(4)?
  let number = (bytes.unpack_le(drawn, width: 4, offset: 0) ?? 0).word_and(2147483647)
  let leaf = host_paths.leaf(target)
  Ok(f"{dir}/.{leaf}.{number}")
}

pure write_failure(staged: Str, error: Str) -> failure.LinkError {
  failure.LinkError.Io(path: staged, message: f"cannot open {staged}: {diagnostics.reason(error)}")
}

proc publish_stdout(image: Bytes) -> Result[Unit, failure.LinkError] {
  match io.write_stdout_bytes(image) {
    Ok(_) => ()
    Err(error) => { return Err(failure.LinkError.Io(path: "-", message: f"write failed: {diagnostics.reason(error.message)}")) }
  }
  match io.flush_stdout() {
    Ok(_) => ()
    Err(error) => { return Err(failure.LinkError.Io(path: "-", message: f"write failed: {diagnostics.reason(error.message)}")) }
  }
  Ok(())
}

# Whether the output names an existing file that is neither a regular file nor a symlink, such as a device or a FIFO.
# Staging and renaming over it would replace the special file with a regular file, so the image is written to it directly.
proc special_target(target: Path) -> Bool {
  match target.metadata() {
    Ok(meta) => meta.kind == "other",
    Err(_) => false
  }
}

proc write_direct(output: Str, target: Path, image: Bytes) -> Result[Unit, failure.LinkError] {
  match target.write(image) {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: output, message: f"cannot write {output}: {diagnostics.reason(error.message)}"))
  }
}

## Publishes the image with the permission bits mode, replacing the target only once it is complete. Executables are 0o755
## and relocatable objects are 0o644. The output `-` is standard output, and an existing special file such as /dev/null is
## written in place.
export proc publish(output: Str, image: Bytes, mode: Int = 0o755) -> Result[Unit, failure.LinkError] {
  if output == "-" { return publish_stdout(image) }
  let target = host_paths.host(output)
  if special_target(target) { return write_direct(output, target, image) }
  let staged_text = staged_path(output)?
  let staged = host_paths.host(staged_text)
  let created = try { staged.write_new(image)?; Ok(()) }
  match created {
    Ok(_) => ()
    Err(error) => { return Err(write_failure(staged_text, error.message)) }
  }
  let published = try {
    defer { let _ = staged.remove() }
    staged.chmod(mode)?
    staged.rename(to: target, overwrite: true)?
  }
  match published {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: output, message: f"cannot write {output}: {diagnostics.reason(error.message)}"))
  }
}

## Publishes two files together: both staged files are complete before either target is replaced, so a failure while
## staging leaves both targets as they were.
export proc publish_pair(first: Str, first_image: Bytes, first_mode: Int, second: Str, second_image: Bytes, second_mode: Int) -> Result[Unit, failure.LinkError] {
  let first_target = host_paths.host(first)
  let second_target = host_paths.host(second)
  if special_target(first_target) or special_target(second_target) {
    publish(first, first_image, first_mode)?
    return publish(second, second_image, second_mode)
  }
  let first_text = staged_path(first)?
  let second_text = staged_path(second)?
  let first_staged = host_paths.host(first_text)
  let second_staged = host_paths.host(second_text)
  let first_created = try { first_staged.write_new(first_image)?; Ok(()) }
  match first_created {
    Ok(_) => ()
    Err(error) => { return Err(write_failure(first_text, error.message)) }
  }
  let second_created = try { second_staged.write_new(second_image)?; Ok(()) }
  match second_created {
    Ok(_) => ()
    Err(error) => {
      let _ = first_staged.remove()
      return Err(write_failure(second_text, error.message))
    }
  }
  let published = try {
    defer {
      let _ = first_staged.remove()
      let _ = second_staged.remove()
    }
    first_staged.chmod(first_mode)?
    second_staged.chmod(second_mode)?
    first_staged.rename(to: first_target, overwrite: true)?
    second_staged.rename(to: second_target, overwrite: true)?
  }
  match published {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: first, message: f"cannot write {first} and {second}: {diagnostics.reason(error.message)}"))
  }
}
