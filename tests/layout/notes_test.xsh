use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.layout.notes

pure chunk(name: Str, kind: Int, align: Int, address: Int, size: Int) -> plan.Chunk {
  plan.Chunk(name: name, kind: kind, flags: abi.SHF_ALLOC, align: align, address: 4096 + address, offset: address, size: size, pieces: [])
}

test adjacent_notes_of_equal_alignment_share_a_segment {
  let found = notes.segments([chunk(".note.a", abi.SHT_NOTE, 4, 0, 32), chunk(".note.b", abi.SHT_NOTE, 4, 32, 36), chunk(".rodata", abi.SHT_PROGBITS, 1, 68, 9)])
  assert found.len() == 1
  assert found[0].kind == abi.PT_NOTE
  assert found[0].offset == 0
  assert found[0].address == 4096
  assert found[0].file_size == 68
  assert found[0].memory_size == 68
  assert found[0].align == 4
}

test a_different_alignment_or_an_intervening_section_starts_another_segment {
  let found = notes.segments([chunk(".note.a", abi.SHT_NOTE, 4, 0, 32), chunk(".note.b", abi.SHT_NOTE, 8, 32, 32), chunk(".rodata", abi.SHT_PROGBITS, 1, 64, 8), chunk(".note.c", abi.SHT_NOTE, 8, 72, 16)])
  assert [segment.offset for segment in found] == [0, 32, 72]
  assert [segment.align for segment in found] == [4, 8, 8]
  assert [segment.file_size for segment in found] == [32, 32, 16]
}

test no_notes_make_no_segment {
  assert notes.segments([chunk(".text", abi.SHT_PROGBITS, 16, 0, 5)]).is_empty()
}

pure note_section(name: Str) -> object.Section {
  object.Section(name: name, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: 4, entry_size: 0, size: 20, link: 0, info: 0, data: bytes.zero(20)?)
}

test an_input_build_id_is_dropped_but_other_notes_get_a_segment {
  let null_section = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let unit = object.Object(name: "x.o",  machine: request.Amd64,  sections: [null_section, note_section(".note.gnu.build-id"), note_section(".note.other")],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], []]))
  let limits = request.Limits()
  let laid = arrange.arrange(plan.Resolution(objects: [unit], sites: {}), request.Amd64, limits)?
  assert [chunk.name for chunk in laid.chunks] == [".note.other"]
  assert [segment.kind for segment in laid.segments if segment.kind == abi.PT_NOTE].len() == 1
}
