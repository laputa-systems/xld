use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.fields
use src.emit.image
use src.layout.arrange
use src.linker.assemble
use src.linker.ehframe
use src.contracts.linker
use src.resolve.symbols

const R_PC32 = 2
const TEXT = 1
const FRAMES = 2

# A CIE as compilers write it for x86-64: version 1, "zR", pointers pc-relative 4-byte.
const CIE = b"\x14\0\0\0\0\0\0\0\x01zR\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"
# The same CIE with "zPR": a pc-relative 4-byte personality pointer, whose field is at offset 18, comes first.
const CIE_PERSONALITY = b"\x1c\0\0\0\0\0\0\0\x01zPR\0\x01\x78\x10\x06\x1b\0\0\0\0\x1b\x0c\x07\x08\x90\x01\0\0\0\0"

pure le(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b""
  }
}

# An FDE of 20 bytes whose CIE starts distance bytes before its CIE pointer field, covering range bytes.
pure fde(distance: Int, range: Int) -> Bytes {
  bytes.concat([b"\x10\0\0\0", le(distance), b"\0\0\0\0", le(range), b"\0\x41\x0e\x10"])
}

pure section(name: Str, flags: Int, align: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: flags, align: align, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure symbol(name: Str, bind: Int, kind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: kind, visibility: 0, place: place)
}

pure reloc(offset: Int, symbol: Int, addend: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: R_PC32, symbol: symbol, addend: addend)
}

# An object with a 16-byte .text, an .eh_frame of the given contents and relocations, and the symbols
# 1 (the section symbol of .text), 2 (a local named helper in .text), 3 (a global named handler, undefined).
pure unit(name: Str, frames: Bytes, relocations: List[object.Relocation]) -> object.Object {
  let text = section(".text", abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, b"\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\xc3")
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [null_section(), text, section(".eh_frame", abi.SHF_ALLOC, 8, frames)], 
    symbols: object.columns_of_symbols([
      symbol("", abi.STB_LOCAL, 0, object.Absolute),
      symbol("", abi.STB_LOCAL, abi.STT_SECTION, object.InSection(TEXT)),
      symbol("helper", abi.STB_LOCAL, 2, object.InSection(TEXT)),
      symbol("handler", abi.STB_GLOBAL, 0, object.Undefined),
    ]), 
    first_global: 3, 
    relocations: object.columns_of_relocation_sections([[], [], relocations]), 
  )
}

# The usual: one CIE and one FDE for the section symbol of .text.
pure plain(name: Str) -> object.Object {
  unit(name, bytes.concat([CIE, fde(28, 16)]), [reloc(32, 1, 0)])
}

pure frame_data(built: ehframe.Built) -> Bytes {
  built.part.sections[0].data
}

pure failed(result: Result[ehframe.Built, failure.LinkError]) -> Bool {
  match result {
    Err(_) => true
    Ok(_) => false
  }
}

pure is_malformed(result: Result[ehframe.Built, failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

pure is_unsupported(result: Result[ehframe.Built, failure.LinkError]) -> Bool {
  match result {
    Err(failure.LinkError.Unsupported {..}) => true
    else => false
  }
}

test records_move_into_the_part_and_the_input_is_discarded {
  let built = ehframe.construct([plain("a.o")], request.Amd64, false)?
  assert built.part.sections.len() == 1
  assert built.part.sections[0].name == ".eh_frame"
  assert frame_data(built) == bytes.concat([CIE, fde(28, 16), b"\0\0\0\0"])
  assert built.objects[0].sections[FRAMES].kind == abi.SHT_NULL
  assert built.objects[0].sections[FRAMES].size == 0
  assert built.objects[0].sections[FRAMES].data == b""
  assert object.relocation_count(built.objects[0].relocations[FRAMES]) == 0
  assert built.objects[0].sections[TEXT].kind == abi.SHT_PROGBITS
}

test the_relocation_follows_its_record_and_names_the_section_by_the_part_symbol {
  let built = ehframe.construct([plain("a.o")], request.Amd64, false)?
  let moved = built.part.relocations[0]
  assert moved.len() == 1
  assert moved[0].offset == 32
  assert moved[0].kind == R_PC32
  assert moved[0].addend == 0
  let target = built.part.symbols[moved[0].symbol]
  assert target.place == object.InObject(0, TEXT)
  assert target.bind == abi.STB_LOCAL
  assert target.name == ""
}

test a_global_is_named_not_located {
  let global = unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(32, 3, 4)])
  let built = ehframe.construct([global], request.Amd64, false)?
  let target = built.part.symbols[built.part.relocations[0][0].symbol]
  assert target.name == "handler"
  assert target.place is object.Undefined
  assert built.part.relocations[0][0].addend == 4
}

test an_fde_of_a_discarded_section_is_dropped {
  var gone = plain("a.o")
  gone = {...gone, sections: [gone.sections[0], {...gone.sections[1], kind: abi.SHT_NULL, size: 0, data: b""}, gone.sections[2]]}
  let built = ehframe.construct([gone, plain("b.o")], request.Amd64, false)?
  # One CIE for both objects, and the live FDE of b.o with its pointer to the shared CIE.
  assert frame_data(built) == bytes.concat([CIE, fde(28, 16), b"\0\0\0\0"])
  assert built.part.relocations[0].len() == 1
  assert built.part.symbols[built.part.relocations[0][0].symbol].place == object.InObject(1, TEXT)
}

test an_fde_without_a_function_or_with_the_null_symbol_is_dropped {
  let none = unit("a.o", bytes.concat([CIE, fde(28, 16)]), [])
  let null_symbol = unit("b.o", bytes.concat([CIE, fde(28, 16)]), [reloc(32, 0, 0)])
  let built = ehframe.construct([none, null_symbol], request.Amd64, true)?
  assert frame_data(built) == bytes.concat([CIE, b"\0\0\0\0"])
  assert built.part.sections[1].size == ehframe.HEADER_SIZE
}

test equal_cies_are_shared_and_pointers_are_rewritten {
  let first = unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(32, 1, 0)])
  let second = unit("b.o", bytes.concat([CIE, fde(28, 8)]), [reloc(32, 2, 0)])
  let built = ehframe.construct([first, second], request.Amd64, false)?
  # The CIE comes first; each FDE counts back to it from its own pointer field.
  assert frame_data(built) == bytes.concat([CIE, fde(28, 16), fde(48, 8), b"\0\0\0\0"])
  assert built.part.relocations[0].len() == 2
  assert built.part.relocations[0][1].offset == 52
}

test cies_with_different_relocations_are_kept_apart {
  let first = unit("a.o", bytes.concat([CIE_PERSONALITY, fde(36, 16)]), [reloc(18, 3, 0), reloc(40, 1, 0)])
  let second = unit("b.o", bytes.concat([CIE_PERSONALITY, fde(36, 16)]), [reloc(18, 3, 8), reloc(40, 1, 0)])
  let same = unit("c.o", bytes.concat([CIE_PERSONALITY, fde(36, 16)]), [reloc(18, 3, 0), reloc(40, 1, 0)])
  let built = ehframe.construct([first, second, same], request.Amd64, false)?
  # Two classes: the addend differs in the second; the third equals the first.
  assert frame_data(built).len() == 2 * CIE_PERSONALITY.len() + 3 * 20 + 4
  assert built.part.relocations[0].len() == 5
}

test a_cie_with_its_own_local_symbol_is_not_shared_across_objects {
  let first = unit("a.o", bytes.concat([CIE_PERSONALITY, fde(36, 16)]), [reloc(18, 2, 0), reloc(40, 1, 0)])
  let second = unit("b.o", bytes.concat([CIE_PERSONALITY, fde(36, 16)]), [reloc(18, 2, 0), reloc(40, 1, 0)])
  let built = ehframe.construct([first, second], request.Amd64, false)?
  assert frame_data(built).len() == 2 * CIE_PERSONALITY.len() + 2 * 20 + 4
}

test the_search_table_is_sized_for_every_live_fde {
  let first = unit("a.o", bytes.concat([CIE, fde(28, 16), fde(48, 8)]), [reloc(32, 1, 0), reloc(52, 1, 8)])
  let built = ehframe.construct([first, plain("b.o")], request.Amd64, true)?
  assert built.part.sections.len() == 2
  assert built.part.sections[1].name == ".eh_frame_hdr"
  assert built.part.sections[1].size == 12 + 8 * 3
  assert built.part.sections[1].data.len() == 12 + 8 * 3
  assert built.part.sections[1].align == 4
  assert built.part.relocations[1].is_empty()
}

test symbols_in_the_consumed_eh_frame_name_its_edges {
  let base = plain("a.o")
  let locals = [
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, object.InSection(FRAMES)),
    symbol("__FRAME_END__", abi.STB_LOCAL, 0, object.InSection(FRAMES)),
    symbol("$d.1", abi.STB_LOCAL, 0, object.InSection(FRAMES)),
  ]
  let with_symbols = {
    ...base,
    symbols: object.columns_of_symbols([object.symbol_at(base.symbols, 0), object.symbol_at(base.symbols, 1), object.symbol_at(base.symbols, 2)] + locals + [object.symbol_at(base.symbols, 3), symbol("__EH_FRAME_BEGIN__", abi.STB_GLOBAL, 0, object.InSection(FRAMES))]),
    first_global: 3 + locals.len() + 1,
  }
  let built = ehframe.construct([with_symbols], request.Amd64, false)?
  let mapped = built.objects[0].symbols
  assert object.symbol_place(mapped, 3) == object.ChunkStart(".eh_frame")
  assert object.symbol_place(mapped, 4) == object.ChunkEnd(".eh_frame")
  assert object.symbol_place(mapped, 5) == object.ChunkStart(".eh_frame")
  assert object.symbol_place(mapped, 7) == object.ChunkStart(".eh_frame")
  assert object.symbol_name(mapped, 7) == "__EH_FRAME_BEGIN__"
}

test an_unrelated_symbol_in_the_consumed_eh_frame_stays_in_the_discarded_section {
  let base = plain("a.o")
  let with_symbols = {
    ...base,
    symbols: object.columns_of_symbols([object.symbol_at(base.symbols, 0), object.symbol_at(base.symbols, 1), object.symbol_at(base.symbols, 2), symbol("unrelated", abi.STB_LOCAL, 0, object.InSection(FRAMES)), object.symbol_at(base.symbols, 3)]),
    first_global: 4,
  }
  let built = ehframe.construct([with_symbols], request.Amd64, false)?
  assert object.symbol_place(built.objects[0].symbols, 3) == object.InSection(FRAMES)
}

test no_input_frames_means_no_part {
  var bare = plain("a.o")
  bare = {...bare, sections: [bare.sections[0], bare.sections[1], {...bare.sections[2], name: ".note.other"}]}
  let built = ehframe.construct([bare], request.Amd64, true)?
  assert built.part.sections.is_empty()
  assert built.objects[0] == bare
}

test a_zero_length_ends_the_section {
  let after = bytes.concat([CIE, fde(28, 16), b"\0\0\0\0", b"\xff\xff"])
  let built = ehframe.construct([unit("a.o", after, [reloc(32, 1, 0)])], request.Amd64, false)?
  assert frame_data(built) == bytes.concat([CIE, fde(28, 16), b"\0\0\0\0"])
}

test the_64_bit_form_is_refused_by_name {
  let long = bytes.concat([b"\xff\xff\xff\xff\x20\0\0\0\0\0\0\0", CIE])
  assert is_unsupported(ehframe.construct([unit("a.o", long, [])], request.Amd64, false))
}

test a_record_that_runs_past_the_section_is_malformed {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, b"\x20\0\0\0\x1c\0\0\0"]), [])], request.Amd64, false))
}

test bytes_after_the_last_record_are_malformed {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, b"\x01\0"]), [])], request.Amd64, false))
}

test an_fde_that_points_nowhere_is_malformed {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(29, 16)]), [reloc(32, 1, 0)])], request.Amd64, false))
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(4096, 16)]), [reloc(32, 1, 0)])], request.Amd64, false))
}

test a_relocation_that_leaves_its_record_is_malformed {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(42, 1, 0)])], request.Amd64, false))
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(200, 1, 0)])], request.Amd64, false))
}

test the_function_relocation_must_be_at_offset_8 {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(36, 1, 0)])], request.Amd64, false))
}

test a_relocation_for_a_symbol_that_does_not_exist_is_malformed {
  assert is_malformed(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(28, 16)]), [reloc(32, 9, 0)])], request.Amd64, false))
}

test an_unknown_relocation_type_is_refused {
  let odd = object.Relocation(offset: 32, kind: 9999, symbol: 1, addend: 0)
  assert is_unsupported(ehframe.construct([unit("a.o", bytes.concat([CIE, fde(28, 16)]), [odd])], request.Amd64, false))
}

test an_augmentation_that_is_not_understood_is_refused {
  let strange = b"\x14\0\0\0\0\0\0\0\x01zQ\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"
  assert is_unsupported(ehframe.construct([unit("a.o", strange, [])], request.Amd64, false))
}

test a_cie_version_that_is_not_understood_is_refused {
  let strange = b"\x14\0\0\0\0\0\0\0\x02zR\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"
  assert is_unsupported(ehframe.construct([unit("a.o", strange, [])], request.Amd64, false))
}

test every_truncation_of_a_section_is_an_answer_not_a_crash {
  let whole = bytes.concat([CIE, fde(28, 16), b"\0\0\0\0"])
  for length in range(whole.len()) {
    let cut = whole.slice(0, length: length)
    let built = ehframe.construct([unit("a.o", cut, [reloc(32, 1, 0)])], request.Amd64, true)
    match built {
      Ok(_) => ()
      Err(_) => ()
    }
  }
}

test every_corruption_of_a_record_is_an_answer_not_a_crash {
  let whole = bytes.concat([CIE, fde(28, 16)])
  for at in range(whole.len()) {
    for value in [0, 1, 3, 255] {
      let bent = bytes.concat([whole.slice(0, length: at), bytes.from_ints([value])?, whole.slice(at + 1)])
      match ehframe.construct([unit("a.o", bent, [reloc(32, 1, 0)])], request.Amd64, true) {
        Ok(_) => ()
        Err(_) => ()
      }
    }
  }
}

# Links the objects as the pipeline does, up to the image, and returns the layout and the file.
type Linked = {layout: plan.Layout, file: Bytes}

pure link_frames(objects: List[object.Object]) -> Result[Linked, failure.LinkError] {
  let built = ehframe.construct(objects, request.Amd64, true)?
  let inputs = symbols.resolve(built.objects)?
  let none = linker.Part(sections: [], symbols: [], relocations: [])
  let resolution = symbols.resolve(built.objects + [assemble.linker_object(built.objects, inputs.sites, request.Amd64, none, built.part, none, request.Request(inputs: [], limits: request.Limits()))?])?
  let limits = request.Limits()
  let layout = arrange.arrange(resolution, request.Amd64, limits)?
  Ok(Linked(layout: layout, file: image.image(resolution, layout, request.Amd64, 0, true)?))
}

pure chunk_named(linked: Linked, name: Str) -> plan.Chunk {
  let found = linked.layout.chunks |> where .name == name
  found[0]
}

pure signed(value: Int) -> Bytes {
  match bytes.pack_signed(value, 4, "little") {
    Ok(packed) => packed
    Err(_) => b""
  }
}

test the_search_table_lists_functions_sorted_with_their_fdes {
  # The later function is described first; the table puts the earlier one first.
  let reversed = unit("a.o", bytes.concat([CIE, fde(28, 16), fde(48, 8)]), [reloc(32, 1, 8), reloc(52, 1, 0)])
  let linked = link_frames([reversed])?
  let hdr = chunk_named(linked, ".eh_frame_hdr")
  let frames = chunk_named(linked, ".eh_frame")
  let text = chunk_named(linked, ".text")
  let contents = linked.file.slice(hdr.offset, length: hdr.size)
  let expected = bytes.concat([
    b"\x01\x1b\x03\x3b",
    signed(frames.address - hdr.address - 4),
    le(2),
    signed(text.address - hdr.address), signed(frames.address + 44 - hdr.address),
    signed(text.address + 8 - hdr.address), signed(frames.address + 24 - hdr.address),
  ])
  assert contents == expected
  assert hdr.size == 12 + 16
}

test an_fde_for_an_empty_range_gets_the_tombstone_and_sorts_last {
  let empty = unit("a.o", bytes.concat([CIE, fde(28, 0), fde(48, 16)]), [reloc(32, 1, 0), reloc(52, 1, 0)])
  let linked = link_frames([empty])?
  let hdr = chunk_named(linked, ".eh_frame_hdr")
  let frames = chunk_named(linked, ".eh_frame")
  let text = chunk_named(linked, ".text")
  let contents = linked.file.slice(hdr.offset, length: hdr.size)
  assert contents.slice(12) == bytes.concat([signed(text.address - hdr.address), signed(frames.address + 44 - hdr.address), le(2147483647), le(0)])
}

test the_search_table_has_a_segment {
  let linked = link_frames([plain("a.o")])?
  let found = linked.layout.segments |> where .kind == abi.PT_GNU_EH_FRAME
  let hdr = chunk_named(linked, ".eh_frame_hdr")
  assert found.len() == 1
  assert found[0].address == hdr.address
  assert found[0].offset == hdr.offset
  assert found[0].file_size == hdr.size
  assert found[0].memory_size == hdr.size
  assert found[0].flags == abi.PF_R
}

test the_search_table_counts_only_live_fdes {
  var gone = plain("a.o")
  gone = {...gone, sections: [gone.sections[0], {...gone.sections[1], kind: abi.SHT_NULL, size: 0, data: b""}, gone.sections[2]]}
  let linked = link_frames([gone, plain("b.o")])?
  let hdr = chunk_named(linked, ".eh_frame_hdr")
  assert hdr.size == 12 + 8
  assert fields.u32("t", linked.file, hdr.offset + 8)? == 1
}
