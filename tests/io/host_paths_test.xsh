use src.elf.names as elfn
use src.io.host_paths

test host_paths_round_trip_raw_bytes {
  let raw = b"dir\xfe/in\xff put.o"
  let text = elfn.decode(raw)
  assert host_paths.host(text).bytes() == raw
  assert elfn.encode(text) == raw
}

test lexical_parent_leaf_and_join_keep_decoded_bytes {
  let text = elfn.decode(b"out/dir\xfe/in\xff.o")
  assert host_paths.parent(text) == elfn.decode(b"out/dir\xfe")
  assert host_paths.leaf(text) == elfn.decode(b"in\xff.o")
  assert host_paths.join(host_paths.parent(text), host_paths.leaf(text)) == text
  assert host_paths.parent(elfn.decode(b"a.o")) == "."
  assert host_paths.parent(elfn.decode(b"/a.o")) == "/"
  assert host_paths.leaf(elfn.decode(b"dir/")) == "dir"
}
