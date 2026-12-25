##! Random bytes from the operating system, for the one option whose output is meant to differ between links.

use src.contracts.failure

## Count bytes from the system's cryptographic source.
export proc secure(count: Int) -> Result[Bytes, failure.LinkError] {
  match random.secure_bytes(count) {
    Ok(drawn) => Ok(drawn)
    Err(error) => Err(failure.LinkError.Io(path: "", message: f"cannot read random bytes: {error.message}"))
  }
}
