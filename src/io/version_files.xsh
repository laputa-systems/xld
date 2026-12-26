##! Reads the files that version scripts and dynamic lists name, and the `VERSION` blocks of linker scripts, into the
##! typed sources src.link passes to src.version.assign. Donor: mold elf/driver.rs and elf/linker_script.rs.

use src.contracts.failure
use src.contracts.request
use src.io.rooting
use src.io.scripts
use src.linker.versioning
use src.version.assign
use src.report.diagnostics
use src.version.versions

proc decoded(path: Str, data: Bytes) -> Result[Str, failure.LinkError] {
  match data.utf8() {
    Ok(text) => Ok(text)
    Err(_) => Err(failure.malformed(path, "not valid UTF-8"))
  }
}

# The donor opens a version script as given, then searches the library paths for it with a leading slash stripped.
proc read_version_script(path: Str, wanted: request.Request) -> Result[Str, failure.LinkError] {
  let stripped = if path.starts_with("/") { path.byte_slice(1) } else { path }
  let chroot = wanted.chroot ?? ""
  var candidates: List[Str] = [rooting.under(chroot, path)]
  for directory in wanted.library_paths {
    let joined = if directory.is_empty() { stripped } else { f"{directory}/{stripped}" }
    candidates += [rooting.under(chroot, joined)]
  }
  for candidate in candidates {
    match fp"{candidate}".read_bytes() {
      Ok(data) => return decoded(candidate, data)
      Err(_) => ()
    }
  }
  Err(failure.LinkError.Io(path: path, message: f"--version-script: file not found: {path}"))
}

proc read_dynamic_list(path: Str) -> Result[Str, failure.LinkError] {
  match fp"{path}".read_bytes() {
    Ok(data) => decoded(path, data)
    Err(error) => Err(failure.LinkError.Io(path: path, message: f"cannot open {path}: {diagnostics.reason(error.message)}"))
  }
}

## Reads the command line's version scripts, then the `VERSION` blocks of linker scripts in input order, and the
## dynamic lists; each is parsed as it is read, so a syntax error fails before the link runs.
export proc read(wanted: request.Request, blocks: List[scripts.VersionBlock]) -> Result[versioning.Sources, failure.LinkError] {
  var script_list: List[assign.Script] = []
  for path in wanted.version_scripts {
    let text = read_version_script(path, wanted)?
    script_list += [assign.Script(source: path, versions: versions.parse(path, text)?)]
  }
  for block in blocks {
    script_list += [assign.Script(source: block.script, versions: versions.parse(block.script, block.text)?)]
  }
  var lists: List[assign.Listing] = []
  for source in wanted.dynamic_list {
    match source {
      request.DynamicFile(path) => {
        let text = read_dynamic_list(path)?
        lists += [assign.Listing(source: path, patterns: versions.parse_dynamic_list(path, text)?)]
      }
      request.DynamicPattern(pattern) => {
        lists += [assign.Listing(source: "<command line>", patterns: [versions.Pattern(text: pattern, cpp: false, seq: 0)])]
      }
    }
  }
  Ok(versioning.Sources(scripts: script_list, lists: lists))
}
