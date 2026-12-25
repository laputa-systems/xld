use src.contracts.abi
use src.contracts.request
use src.linker.buildid

test the_note_has_the_gnu_header_and_a_zeroed_id {
  let part = buildid.part(request.Sha1)
  let note = part.sections[0]
  assert note.name == ".note.gnu.build-id"
  assert note.kind == abi.SHT_NOTE
  assert note.flags == abi.SHF_ALLOC
  assert note.align == 4
  assert note.size == 36
  assert note.data == bytes.concat([b"\x04\0\0\0\x14\0\0\0\x03\0\0\0GNU\0", bytes.zero(20)?])
  assert part.relocations == [[]]
}

test each_form_names_its_length {
  assert [buildid.size(id) for id in [request.NoId, request.Md5, request.Sha1, request.Sha256, request.Uuid]] == [0, 16, 20, 32, 16]
}

test no_id_adds_nothing {
  assert buildid.part(request.NoId).sections.is_empty()
}

test a_given_id_is_written_and_the_descriptor_padded_to_four_bytes {
  let note = buildid.part(request.Hex(b"\xde\xad\xbe\xef\x01")).sections[0]
  assert note.size == 24
  assert note.data == b"\x04\0\0\0\x05\0\0\0\x03\0\0\0GNU\0\xde\xad\xbe\xef\x01\0\0\0"
}
