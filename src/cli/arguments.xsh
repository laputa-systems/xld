##! Turns a GNU ld-style command line into a Request. An option that is not implemented is refused, never ignored.

use src.contracts.failure
use src.contracts.request

## What the command line asks for.
export enum Action { Link(request.Request), ShowVersion }

const LIMITS = {input_bytes: 4294967296, output_bytes: 4294967296, sections: 4194304, symbols: 67108864, relocations: 268435456}

pure machine_named(name: Str) -> Result[request.Machine, failure.LinkError] {
  if name == "elf_x86_64" { return Ok(request.Amd64) }
  if name == "aarch64linux" or name == "aarch64elf" { return Ok(request.Arm64) }
  Err(failure.unsupported(f"-m {name}"))
}

pure invalid_id(value: Str) -> failure.LinkError {
  failure.LinkError.Usage(message: f"invalid --build-id argument: {value}")
}

pure hex_digit(code: Int) -> Int? {
  if code >= 48 and code <= 57 { return code - 48 }
  if code >= 97 and code <= 102 { return code - 87 }
  if code >= 65 and code <= 70 { return code - 55 }
  null
}

# The bytes of 0xHEX: an even, nonzero number of hexadecimal digits.
pure hex_id(value: Str) -> Result[Bytes, failure.LinkError] {
  let digits = value.byte_slice(2)
  if digits.is_empty() or digits.byte_len() % 2 != 0 { return Err(invalid_id(value)) }
  var values: List[Int] = []
  for index in range(digits.byte_len() / 2) {
    let high = hex_digit(digits.byte_at(index * 2) ?? 0)
    let low = hex_digit(digits.byte_at(index * 2 + 1) ?? 0)
    if high == null or low == null { return Err(invalid_id(value)) }
    values += [(high ?? 0) * 16 + (low ?? 0)]
  }
  match bytes.from_ints(values) {
    Ok(packed) => Ok(packed)
    Err(_) => Err(invalid_id(value))
  }
}

# `fast` is a SHA-256 digest, as in the donor.
pure build_id_named(value: Str) -> Result[request.BuildId, failure.LinkError] {
  match value {
    "none" => Ok(request.NoId)
    "uuid" => Ok(request.Uuid)
    "md5" => Ok(request.Md5)
    "sha1" => Ok(request.Sha1)
    "sha256" => Ok(request.Sha256)
    "fast" => Ok(request.Sha256)
    else => {
      if value.starts_with("0x") or value.starts_with("0X") { return Ok(request.Hex(hex_id(value)?)) }
      Err(invalid_id(value))
    }
  }
}

## Parses the arguments after the program name.
export pure parse(argv: List[Str]) -> Result[Action, failure.LinkError] {
  var wanted = request.Request(inputs: [], limits: LIMITS)
  var index = 0
  while index < argv.len() {
    let option = argv[index]
    index += 1
    if option in ["-o", "-m", "-e", "--entry", "--output"] {
      if index == argv.len() { return Err(failure.LinkError.Usage(message: f"option {option}: argument missing")) }
      let value = argv[index]
      index += 1
      if option == "-o" or option == "--output" {
        wanted.output = value
      } else if option == "-m" {
        wanted.machine = machine_named(value)?
      } else {
        wanted.entry = value
      }
    } else if option == "--version" or option == "-v" {
      return Ok(ShowVersion)
    } else if option == "-static" or option == "--static" {
      continue
    } else if option == "-s" or option == "--strip-all" {
      wanted.strip_all = true
    } else if option == "--build-id" {
      wanted.build_id = request.Sha1
    } else if option.starts_with("--build-id=") {
      wanted.build_id = build_id_named(option.byte_slice(11))?
    } else if option == "--no-build-id" {
      wanted.build_id = request.NoId
    } else if option.starts_with("-") {
      return Err(failure.unsupported(f"option {option}"))
    } else {
      wanted.inputs += [request.File(option)]
    }
  }
  Ok(Link(wanted))
}
