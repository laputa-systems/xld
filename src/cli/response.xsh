##! Splits the text of a response file into arguments, as the donor does (`mold/common/response_file.rs`).

use src.contracts.failure

# White space is the donor's: space, tab, newline, vertical tab, form feed, carriage return.
pure is_space(byte: Int) -> Bool {
  byte == 32 or (byte >= 9 and byte <= 13)
}

## Splits text into arguments. White space separates; single and double quotes group and are removed; a backslash
## keeps the next character literally, also inside quotes. An unclosed quote or a trailing backslash is an error.
export pure split(text: Str) -> Result[List[Str], failure.LinkError] {
  let premature = failure.LinkError.Usage(message: "premature end of input")
  var arguments: List[Str] = []
  var pieces: List[Str] = []
  var started = false
  var quote = 0
  var from = 0
  var at = 0
  let end = text.byte_len()
  while at < end {
    let byte = text.byte_at(at) ?? 0
    if byte == 92 {
      if at + 1 >= end { return Err(premature) }
      pieces += [text.byte_slice(from, length: at - from)]
      started = true
      from = at + 1
      at += 2
    } else if quote != 0 {
      if byte == quote {
        pieces += [text.byte_slice(from, length: at - from)]
        from = at + 1
        quote = 0
      }
      at += 1
    } else if byte == 39 or byte == 34 {
      pieces += [text.byte_slice(from, length: at - from)]
      started = true
      from = at + 1
      quote = byte
      at += 1
    } else if is_space(byte) {
      pieces += [text.byte_slice(from, length: at - from)]
      if started or pieces.join("") != "" { arguments += [pieces.join("")] }
      pieces = []
      started = false
      from = at + 1
      at += 1
    } else {
      at += 1
    }
  }
  if quote != 0 { return Err(premature) }
  pieces += [text.byte_slice(from, length: end - from)]
  if started or pieces.join("") != "" { arguments += [pieces.join("")] }
  Ok(arguments)
}
