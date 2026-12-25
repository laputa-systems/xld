##! Publishes the output. The inputs are read by `src/io/inputs.xsh`.

use src.contracts.failure

## Publishes the image as an executable file, replacing the target only once it is complete.
export proc publish(output: Str, image: Bytes) -> Result[Unit, failure.LinkError] {
  let target = fp"{output}"
  let staged = fs.temp_sibling(target)
  let written = try {
    defer { let _ = staged.remove() }
    staged.write_new(image)?
    staged.chmod(0o755)?
    staged.rename(to: target, overwrite: true)?
  }
  match written {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: output, message: f"cannot write {output}: {error.message}"))
  }
}
