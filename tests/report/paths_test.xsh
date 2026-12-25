use src.report.paths

test paths_clean_resolves_dots_without_the_file_system {
  assert paths.clean("a/./b/../c") == "a/c"
  assert paths.clean("/a/../..") == "/"
  assert paths.clean("../a") == "../a"
  assert paths.clean("../../a/b") == "../../a/b"
  assert paths.clean("a/../../b") == "../b"
  assert paths.clean("a/b/../../../c") == "../c"
  assert paths.clean("..") == ".."
  assert paths.clean("/..") == "/"
  assert paths.clean("./a.o") == "a.o"
  assert paths.clean("") == "."
}

test a_label_normalizes_an_archive_path_but_not_the_member {
  assert paths.label("./dir/../libx.a(c.o)") == "libx.a(c.o)"
  assert paths.label("dir/libx.a(./c.o)") == "dir/libx.a(./c.o)"
  assert paths.label("./dir/a.o") == "dir/a.o"
  assert paths.label("<linker>") == "<linker>"
}
