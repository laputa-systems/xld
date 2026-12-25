##! Failures of a link. A link that fails publishes no output.

## Every failure a link reports. Unsupported means the request may be valid and xld refuses it by name.
export error LinkError =
  Usage(message: Str) |
  Unsupported(feature: Str, message: Str) |
  Io(path: Str, message: Str) |
  Malformed(input: Str, message: Str) |
  Undefined(symbol: Str, input: Str, message: Str) |
  Duplicate(symbol: Str, first: Str, second: Str, message: Str) |
  Overflow(input: Str, section: Str, offset: Int, message: Str) |
  Report(lines: List[Str]) |
  Limit(limit: Str, message: Str)

## Refuses a feature by name.
export pure unsupported(feature: Str) -> LinkError {
  LinkError.Unsupported(feature: feature, message: f"unsupported: {feature}")
}

## Rejects a broken input file.
export pure malformed(input: Str, problem: Str) -> LinkError {
  LinkError.Malformed(input: input, message: f"{input}: malformed: {problem}")
}
