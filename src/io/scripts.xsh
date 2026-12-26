##! Turns the commands of a linker script that is an input file into what the reader acts on: the files it names, found
##! as the donor finds them, and the symbol assignments, PROVIDE commands and VERSION blocks it carries, which are kept
##! as typed values for the units that apply them. Donor: mold elf/linker_script.rs `resolve_path`, `parse_linker_script`.

use src.contracts.failure
use src.contracts.request
use src.elf.fields
use src.io.rooting
use src.script.expr
use src.script.parse
use src.script.tokens

## Where a file a script names is, or what is searched for.
export enum Target { Opened(Str), Searched(Str) }

## One file of INPUT or GROUP, in script order.
export type Named = {target: Target, as_needed: Bool, line: Int}

## `PROVIDE(NAME = EXPR)` or `PROVIDE_HIDDEN(NAME = EXPR)` at `line` of `script`.
export type Provision = {name: Str, value: expr.Expr, hidden: Bool, script: Str, line: Int}

## `NAME = VALUE;` at `line` of `script`.
export type Assignment = {name: Str, value: parse.Value, script: Str, line: Int}

## The text of a `VERSION { ... }` block, led by one newline for each line before it, as `src.script.parse` keeps it.
export type VersionBlock = {text: Str, script: Str, line: Int}

## Everything a script holds, in script order.
export type Contents = {files: List[Named], provides: List[Provision], assignments: List[Assignment], versions: List[VersionBlock]}

# The machine field of an ELF header, for `-m`'s machines.
const EM_X86_64 = 62
const EM_AARCH64 = 183

## Whether a file is there. A directory is not a file the linker reads.
export proc present(path: Path) -> Bool {
  match path.kind(follow_symlinks: true) {
    Ok(kind) => kind == "file"
    Err(_) => false
  }
}

# Whether the file starts like an ELF object of another machine than the link's. The donor skips such a file while it
# searches for the one a script names, and goes on to the next place.
proc other_machine(path: Path, machine: request.Machine?) -> Bool {
  if machine == null { return false }
  match path.read_prefix(20) {
    Ok(head) => {
      if head.len() < 20 or !head.starts_with(b"\x7fELF") { return false }
      match fields.u16(path.display(), head, 18) {
        Ok(found) => found != (if machine == request.Amd64 { EM_X86_64 } else { EM_AARCH64 })
        Err(_) => false
      }
    }
    Err(_) => false
  }
}

# An existing file that can join this link.
proc usable(candidate: Str, machine: request.Machine?) -> Bool {
  let path = fp"{candidate}"
  present(path) and !other_machine(path, machine)
}

# Whether the script lies in the sysroot. A symlinked script is judged by the directory it is found in, as the donor
# does. Without a sysroot every script does.
proc in_sysroot(script: Str, sysroot: Str) -> Bool {
  if sysroot.is_empty() { return true }
  let parent = fp"{script}".parent().display()
  let directory = if parent.is_empty() { "." } else { parent }
  let inside = fp"{directory}".resolve() ?? null
  let root = fp"{sysroot}".resolve() ?? null
  if inside == null or root == null { return false }
  (inside ?? p"/").starts_with(root ?? p"/")
}

pure not_found(script: Str, line: Int, name: Str) -> failure.LinkError {
  tokens.malformed_at(script, line, f"library not found: {name}")
}

# The file a named member is: absolute names are in the sysroot when the script is, `=NAME` is always, a relative name
# is next to the script and then as given, then under each library directory.
proc locate(script: Str, member: parse.Member, wanted: request.Request) -> Result[Target, failure.LinkError] {
  let sysroot = wanted.sysroot ?? ""
  let chroot = wanted.chroot ?? ""
  match member.source {
    parse.Library(name) => Ok(Searched(name))
    parse.Sysroot(rest) => Ok(Opened(rooting.under(chroot, sysroot + rest)))
    parse.File(name) => {
      let absolute = name.starts_with("/")
      if absolute and in_sysroot(script, sysroot) { return Ok(Opened(rooting.under(chroot, sysroot + name))) }
      if !absolute {
        let parent = fp"{script}".parent().display()
        let beside = if parent.is_empty() { name } else { fp"{parent}/{name}".normalize().display() }
        if usable(beside, wanted.machine) { return Ok(Opened(beside)) }
      }
      let direct = rooting.under(chroot, name)
      if usable(direct, wanted.machine) { return Ok(Opened(direct)) }
      for directory in wanted.library_paths {
        let relative = if absolute { name.byte_slice(1) } else { name }
        let candidate = if directory.is_empty() { relative } else { f"{directory}/{relative}" }
        let host = rooting.under(chroot, candidate)
        if usable(host, wanted.machine) { return Ok(Opened(host)) }
      }
      Err(not_found(script, member.line, name))
    }
  }
}

## Reads the script `name` with contents `data`. `OUTPUT_FORMAT` is skipped, as the donor skips it. A command the donor
## does not read (`OUTPUT_ARCH`, `OUTPUT`, `ENTRY`, `SEARCH_DIR`, `EXTERN`) is refused by name, and so is what the
## parser refuses. `PROVIDE` fails with `-r`, as in the donor.
export proc read(name: Str, data: Bytes, wanted: request.Request) -> Result[Contents, failure.LinkError] {
  var found = Contents(files: [], provides: [], assignments: [], versions: [])
  for located in parse.parse(name, data)? {
    match located.command {
      parse.OutputFormat(_) => ()
      parse.Input(members) => {
        for member in members { found.files += [Named(target: locate(name, member, wanted)?, as_needed: member.as_needed, line: member.line)] }
      }
      parse.InputGroup(members) => {
        for member in members { found.files += [Named(target: locate(name, member, wanted)?, as_needed: member.as_needed, line: member.line)] }
      }
      parse.Provide(symbol, value, hidden) => {
        if wanted.output_kind == request.Relocatable { return Err(tokens.malformed_at(name, located.line, "not supported with -r")) }
        found.provides += [Provision(name: symbol, value: value, hidden: hidden, script: name, line: located.line)]
      }
      parse.Assign(symbol, value) => found.assignments += [Assignment(name: symbol, value: value, script: name, line: located.line)]
      parse.Version(text) => found.versions += [VersionBlock(text: text, script: name, line: located.line)]
      parse.OutputArch(_) => { return Err(tokens.refuse(name, located.line, "OUTPUT_ARCH")) }
      parse.Output(_) => { return Err(tokens.refuse(name, located.line, "OUTPUT")) }
      parse.Entry(_) => { return Err(tokens.refuse(name, located.line, "ENTRY")) }
      parse.SearchDir(_) => { return Err(tokens.refuse(name, located.line, "SEARCH_DIR")) }
      parse.Extern(_) => { return Err(tokens.refuse(name, located.line, "EXTERN")) }
    }
  }
  Ok(found)
}

## The `--defsym` definitions the assignments of a script stand for, in script order. The donor appends them to the
## command line's `--defsym` list, so they come after those on the command line.
export pure defsyms(assignments: List[Assignment]) -> List[request.Defsym] {
  [request.Defsym(name: item.name, value: value_of(item.value)) for item in assignments]
}

pure value_of(value: parse.Value) -> request.DefsymValue {
  match value {
    parse.Number(number) => request.DefsymAddress(number)
    parse.Symbol(name) => request.DefsymSymbol(name)
  }
}
