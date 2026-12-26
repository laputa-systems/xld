##! Host paths from the decoded text that carries arbitrary name bytes (`src.elf.names`). Command-line arguments, response
##! files, linker script tokens and archive members are decoded text; opening a file restores the bytes they were decoded
##! from, and a host path that is shown as text is decoded the same way.

use src.elf.names as elfn
use src.report.paths

## The host path whose bytes the decoded text holds. Text that was decoded from a valid UTF-8 path becomes those bytes; a
## byte that was not part of a valid sequence is returned to that byte. Decoded text holding a NUL has no host path and
## opens nothing.
export pure host(text: Str) -> Path {
  Path.parse_bytes(elfn.encode(text)) ?? p""
}

## The decoded text of a host path that came from the operating system, recovering the bytes it holds.
export pure shown(path: Path) -> Str {
  elfn.decode(path.bytes())
}

# The last `/` in a path, or -1.
pure last_slash(path: Str) -> Int {
  var at = path.byte_len() - 1
  while at >= 0 {
    if path.byte_at(at) == 47 { return at }
    at -= 1
  }
  -1
}

## The decoded parent of the decoded path `text`, lexical as `Path.parent` reads it.
export pure parent(text: Str) -> Str {
  var stop = text.byte_len()
  while stop > 1 and text.byte_at(stop - 1) == 47 { stop -= 1 }
  let cut = last_slash(text[0..stop])
  if cut < 0 { return "." }
  if cut == 0 { return "/" }
  paths.clean(text.byte_slice(0, cut))
}

## The decoded last component of the decoded path `text`, lexical as `Path.name` reads it.
export pure leaf(text: Str) -> Str {
  var stop = text.byte_len()
  while stop > 1 and text.byte_at(stop - 1) == 47 { stop -= 1 }
  let cut = last_slash(text[0..stop])
  text.byte_slice(cut + 1, length: stop - cut - 1)
}

## The decoded path `child` beneath `directory`, with one separator between them.
export pure join(directory: Str, child: Str) -> Str {
  if directory.is_empty() { child } else if directory.ends_with("/") { directory + child } else { directory + "/" + child }
}
