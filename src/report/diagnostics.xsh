##! The diagnostic lines the donor prints, with colors when the request asks for them.

## Strips the host's path prefix and `(os error N)` suffix from an error message, leaving the text C's strerror
## gives as the donor reports it.
export pure reason(message: Str) -> Str {
  var text = message
  let marker = text.find(" (os error ")
  if marker != null { text = text.byte_slice(0, marker ?? text.byte_len()) }
  let split = text.find(": ")
  if split != null { text = text.byte_slice((split ?? 0) + 2) }
  text
}

## An unrecoverable error line. The donor always calls these fatal and names the program mold.
export pure fatal(color: Bool, message: Str) -> Str {
  if color { return "mold: \x1b[0;1;31mfatal:\x1b[0m " + message }
  "mold: fatal: " + message
}

## An error line. Colored diagnostics use the donor's wording.
export pure error(color: Bool, message: Str) -> Str {
  if color { return "mold: \x1b[0;1;31merror:\x1b[0m " + message }
  "xld: error: " + message
}

## A warning line. Colored diagnostics use the donor's wording.
export pure warning(color: Bool, message: Str) -> Str {
  if color { return "mold: \x1b[0;1;35mwarning:\x1b[0m " + message }
  "xld: warning: " + message
}
