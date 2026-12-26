use src.contracts.abi
use src.linker.packagemeta

test no_metadata_or_empty_metadata_adds_nothing {
  assert packagemeta.part(null).sections.is_empty()
  assert packagemeta.part(b"").sections.is_empty()
}

test the_note_holds_the_metadata_after_the_fdo_header {
  let part = packagemeta.part(bytes.from_text("{\"foo\":\"bar\"}"))
  assert part.sections.len() == 1
  assert part.relocations == [[]]
  let note = part.sections[0]
  assert note.name == ".note.package"
  assert note.kind == abi.SHT_NOTE
  assert note.flags == abi.SHF_ALLOC
  assert note.align == 4
  # 13 metadata bytes, the NUL terminator and the header fit in two 4-byte words of padding.
  assert note.size == 32
  assert note.data == bytes.concat([b"\x04\0\0\0\x10\0\0\0\x7e\x1a\xfe\xcaFDO\0", bytes.from_text("{\"foo\":\"bar\"}"), b"\0\0\0"])
}

test arbitrary_bytes_need_no_terminator_beyond_the_one_nul {
  let part = packagemeta.part(bytes.from_ints([255, 65, 123, 125])?)
  let data = part.sections[0].data
  assert data.len() == 24
  assert data[0..12] == b"\x04\0\0\0\x08\0\0\0\x7e\x1a\xfe\xca"
  assert data[12..16] == b"FDO\0"
  assert data[16..20] == bytes.from_ints([255, 65, 123, 125])?
  assert data[20..24] == b"\0\0\0\0"
}
