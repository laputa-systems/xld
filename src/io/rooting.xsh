##! Path handling for `--chroot` and for the files read before `-C` changes the directory.

use src.io.host_paths
use src.report.paths

## The donor's `apply_chroot`: an absolute path is resolved under `chroot`; any other path is returned as written.
export pure under(chroot: Str, path: Str) -> Str {
  if chroot.is_empty() or !path.starts_with("/") { return path }
  join(chroot, paths.clean(path))
}

## Joins `root` and `path` as the donor joins a chroot with a path whose leading slash it strips.
export pure join(root: Str, path: Str) -> Str {
  let tail = if path.starts_with("/") { path.byte_slice(1) } else { path }
  if root.is_empty() { return path }
  let base = paths.clean(root)
  if base == "/" { return "/" + tail }
  if tail.is_empty() { return base }
  paths.clean(f"{base}/{tail}")
}

## Turns a path the command line names into the path to open before `-C` changes the directory: `--chroot` applies to
## absolute paths and a relative path is taken from `base`, the directory the command line started in.
export pure pre_chdir(root: Str, base: Path, path: Str) -> Str {
  let applied = under(root, path)
  if applied.starts_with("/") { return paths.clean(applied) }
  paths.clean(f"{host_paths.shown(base)}/{applied}")
}
