##! Lexical path normalization for report text, as the donor prints file names.
##! Donor: mold common/path.rs `clean_path` and elf/input_files.rs `display_file`.

# The index of the last `/`, or -1.
pure last_slash(path: Str) -> Int {
  var at = path.byte_len() - 1
  while at >= 0 {
    if path.byte_at(at) == 47 { return at }
    at -= 1
  }
  -1
}

# The index of the last `(`, or -1.
pure last_open(text: Str) -> Int {
  var at = text.byte_len() - 1
  while at >= 0 {
    if text.byte_at(at) == 40 { return at }
    at -= 1
  }
  -1
}

## Normalizes a path without consulting the file system: drops `.` and empty components, resolves `..` against the
## component before it, and keeps `..` at the start of a relative path. An empty path is `.`.
export pure clean(path: Str) -> Str {
  let absolute = path.starts_with("/")
  var parts: List[Str] = []
  for part in path.split("/") {
    if part == "" or part == "." { continue }
    if part == ".." {
      if !parts.is_empty() and parts[parts.len() - 1] != ".." {
        parts = parts[0..parts.len() - 1]
      } else if !absolute {
        parts += [".."]
      }
      continue
    }
    parts += [part]
  }
  if absolute { return "/" + parts.join("/") }
  if parts.is_empty() { return "." }
  parts.join("/")
}

## How a file label appears in diagnostics: an archive member `archive(member)` normalizes only the archive's path, as
## the donor's display_file does; any other label is a path and is normalized whole.
export pure label(name: Str) -> Str {
  if name.ends_with(")") {
    let open = last_open(name)
    if open > 0 {
      let prefix = name.byte_slice(0, open)
      let rest = name.byte_slice(open)
      return clean(prefix) + rest
    }
  }
  clean(name)
}
