##! Publishes the output. The inputs are read by `src/io/inputs.xsh`.

use src.contracts.failure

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
