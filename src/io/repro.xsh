##! The `--repro` archive: the command line, the linker's identity and the input files, in the donor's tar layout.
##! Donor: mold common/tar.rs and elf/passes.rs `create_response_file`, `write_repro_file`.

use src.cli.identity
use src.contracts.failure
use src.elf.names as elfn
use src.io.host_paths
use src.io.rooting
use src.report.paths

## One file read during the link, with the name it was opened under, kept for the archive.
export type Capture = {name: Str, data: Bytes}

type Entry = {name: Str, data: Bytes}

pure zeroes(count: Int) -> Bytes {
  b"\x00".repeat(count) ?? b""
}

# Rounds a length up to the tar block size.
pure padding(length: Int) -> Bytes {
  let rest = length % 512
  if rest == 0 { return b"" }
  zeroes(512 - rest)
}

pure ints(values: List[Int]) -> Result[Bytes, failure.LinkError] {
  match bytes.from_ints(values) {
    Ok(data) => Ok(data)
    Err(_) => Err(failure.LinkError.Limit(limit: "repro", message: "cannot build the repro archive"))
  }
}

# One Ustar header block, with the octal fields the donor writes.
pure ustar_header(name: Str, mode: Str, size: Int, typeflag: Int) -> Result[Bytes, failure.LinkError] {
  var values: List[Int] = []
  for _ in range(512) { values += [0] }
  for index in range(name.byte_len()) { values[index] = name.byte_at(index) ?? 0 }
  for index in range(mode.byte_len()) { values[100 + index] = mode.byte_at(index) ?? 0 }
  var remaining = size
  var at = 134
  while at >= 124 {
    values[at] = 48 + remaining % 8
    remaining = remaining / 8
    at -= 1
  }
  for index in range(8) { values[148 + index] = 32 }
  values[156] = typeflag
  for index in range(5) { values[257 + index] = "ustar".byte_at(index) ?? 0 }
  values[263] = 48
  values[264] = 48
  var sum = 0
  for value in values { sum += value }
  var rest = sum
  at = 153
  while at >= 148 {
    values[at] = 48 + rest % 8
    rest = rest / 8
    at -= 1
  }
  values[154] = 0
  values[155] = 32
  ints(values)
}

# The donor's PAX path record: its length includes the digits of the length itself.
pure pax_path(basedir: Str, path: Str) -> Bytes {
  let full = paths.clean(f"{basedir}/{path}")
  let encoded = elfn.encode(full)
  let body = 7 + encoded.len()
  let first = body + f"{body}".byte_len()
  let total = body + f"{first}".byte_len()
  bytes.concat([bytes.from_text(f"{total} path="), encoded, b"\n"])
}

pure quote(arg: Str) -> Str {
  "\"" + arg.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\"\n"
}

## The response file that re-runs the link from the extracted archive, as the donor writes it.
export pure response(args: List[Str], cwd: Str) -> Str {
  let stripped = if cwd.starts_with("/") { cwd.byte_slice(1) } else { cwd }
  var text = "-C\n" + quote(stripped)
  if cwd != "/" {
    var line = "--chroot .."
    let slashes = cwd.split("/").len() - 1
    for _ in range(slashes - 1) { line += "/.." }
    text += line + "\n"
  }
  for arg in args {
    if arg != "-repro" and arg != "--repro" { text += quote(arg) }
  }
  text
}

# Packs one file with a PAX path record and a Ustar header, padded to whole 512-byte blocks.
pure append_entry(chunks: List[Bytes], basedir: Str, entry: Entry) -> Result[List[Bytes], failure.LinkError] {
  var out = chunks
  let attr = pax_path(basedir, entry.name)
  let attr_header = ustar_header("/", "", attr.len(), 120)?
  let data_header = ustar_header("", "0000664", entry.data.len(), 48)?
  out += [attr_header, attr, padding(attr.len()), data_header, entry.data, padding(entry.data.len())]
  Ok(out)
}

## The bytes of the whole archive: response.txt, version.txt and each captured file once, sorted by name.
export pure pack(output: Str, command_line: List[Str], cwd: Str, captures: List[Capture]) -> Result[Bytes, failure.LinkError] {
  let leaf = host_paths.leaf(output)
  let basedir = f"{leaf}.repro"
  var chunks: List[Bytes] = []
  chunks = append_entry(chunks, basedir, Entry(name: "response.txt", data: elfn.encode(response(command_line, cwd))))?
  chunks = append_entry(chunks, basedir, Entry(name: "version.txt", data: bytes.from_text(f"{identity.VERSION}\n")))?
  var seen: Map[Bool] = {}
  for item in captures |> sort-by .name {
    if item.name in seen { continue }
    seen[item.name] = true
    let named = if item.name.starts_with("/") { item.name } else { paths.clean(f"{cwd}/{item.name}") }
    chunks = append_entry(chunks, basedir, Entry(name: named, data: item.data))?
  }
  chunks += [zeroes(1024)]
  Ok(bytes.concat(chunks))
}

## Writes `<output>.repro.tar` when the request asks for a repro archive. The output path is resolved under `--chroot`;
## a relative path is taken from the current directory.
export proc write_archive(output: Str, chroot: Str, command_line: List[Str], captures: List[Capture]) -> Result[Unit, failure.LinkError] {
  let path = f"{rooting.under(chroot, output)}.repro.tar"
  let cwd = match fs.cwd() {
    Ok(found) => host_paths.shown(found)
    Err(error) => { return Err(failure.LinkError.Io(path: path, message: f"cannot get current directory: {error.message}")) }
  }
  let data = pack(output, command_line, cwd, captures)?
  match host_paths.host(path).write(data) {
    Ok(_) => Ok(())
    Err(error) => Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {error.message}"))
  }
}
