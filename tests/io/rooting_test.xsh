use src.io.rooting

test chroot_applies_to_absolute_paths_only {
  assert rooting.under("", "/a/./b") == "/a/./b"
  assert rooting.under("/r", "/a/../b/c.o") == "/r/b/c.o"
  assert rooting.under("/r", "rel/a.o") == "rel/a.o"
  assert rooting.under("/", "/a.o") == "/a.o"
}

test join_strips_a_leading_slash_and_cleans {
  assert rooting.join("/r", "/a.o") == "/r/a.o"
  assert rooting.join("/r", "dir/../a.o") == "/r/a.o"
  assert rooting.join("/", "/a.o") == "/a.o"
  assert rooting.join("/r", "") == "/r"
}

test pre_chdir_resolves_relative_paths_against_the_starting_directory {
  assert rooting.pre_chdir("", p"/base", "x/./y.o") == "/base/x/y.o"
  assert rooting.pre_chdir("/root", p"/base", "/a.o") == "/root/a.o"
  assert rooting.pre_chdir("root", p"/base", "/a.o") == "/base/root/a.o"
}
