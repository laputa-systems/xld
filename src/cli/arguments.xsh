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
    } else if option == "--eh-frame-hdr" {
      wanted.eh_frame_hdr = true
    } else if option == "--no-eh-frame-hdr" {
      wanted.eh_frame_hdr = false
    } else if option == "-s" or option == "--strip-all" {
      wanted.strip_all = true
    } else if option.starts_with("-") {
      return Err(failure.unsupported(f"option {option}"))
    } else {
      wanted.inputs += [request.File(option)]
    }
  }
  Ok(Link(wanted))
}
