##! Publishes the output. The inputs are read by `src/io/inputs.xsh`.

use src.contracts.failure

## Publishes the image with the permission bits mode, replacing the target only once it is complete. Executables are 0o755
## and relocatable objects are 0o644.
export proc publish(output: Str, image: Bytes, mode: Int = 0o755) -> Result[Unit, failure.LinkError] {
  let target = fp"{output}"
  let special = match target.kind(follow_symlinks: true) {
    Ok(kind) => if let found = kind { found != "file" } else { false }
    Err(_) => false
  }
  if special {
    match target.write(image) {
      Ok(_) => return Ok(())
      Err(error) => return Err(failure.LinkError.Io(path: output, message: f"cannot write {output}: {error.message}"))
    }
  }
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

## Publishes two files together: both staged files are complete before either target is replaced, so a failure while
## staging leaves both targets as they were.
export proc publish_pair(first: Str, first_image: Bytes, first_mode: Int, second: Str, second_image: Bytes, second_mode: Int) -> Result[Unit, failure.LinkError] {
  let first_target = fp"{first}"
  let second_target = fp"{second}"
  let first_staged = fs.temp_sibling(first_target)
  let second_staged = fs.temp_sibling(second_target)
  let written = try {
    defer {
      let _ = first_staged.remove()
      let _ = second_staged.remove()
    }
    first_staged.write_new(first_image)?
    first_staged.chmod(first_mode)?
    second_staged.write_new(second_image)?
    second_staged.chmod(second_mode)?
    first_staged.rename(to: first_target, overwrite: true)?
    second_staged.rename(to: second_target, overwrite: true)?
  }
  match written {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: first, message: f"cannot write {first} and {second}: {error.message}"))
  }
}
