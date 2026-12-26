use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.image
use src.emit.symbols

pure section(name: Str, kind: Int, flags: Int, align: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

# Sections: 1 .text, 2 .data, 3 .debug_info (compressible), 4 .bss (NOBITS).
pure fixture() -> plan.Resolution {
  let unit = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, b"\x90".repeat(16)?),
      section(".data", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, b"data".repeat(4)?),
      section(".debug_info", abi.SHT_PROGBITS, 0, 1, b"x".repeat(64)?),
      object.Section(name: ".bss", kind: abi.SHT_NOBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 1, entry_size: 0, size: 16, link: 0, info: 0, data: b""),
    ], 
    symbols: object.columns_of_symbols([object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], [], [], []]), 
  )
  plan.Resolution(objects: [unit], sites: {})
}

pure layout_of(ordered: Bool = false) -> plan.Layout {
  let segments = [plan.Segment(kind: abi.PT_LOAD, flags: abi.PF_R + abi.PF_W + abi.PF_X, offset: 4096, address: 4096, file_size: 4112, memory_size: 4128, align: 4096)]
  plan.Layout(
    chunks: [
      plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, address: 4096, offset: 4096, size: 16, pieces: [plan.Piece(object: 0, section: 1, offset: 0)]),
      plan.Chunk(name: ".data", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 1, address: 8192, offset: 8192, size: 16, pieces: [plan.Piece(object: 0, section: 2, offset: 0)]),
      plan.Chunk(name: ".debug_info", kind: abi.SHT_PROGBITS, flags: 0, align: 1, address: 0, offset: 9000, size: 64, pieces: [plan.Piece(object: 0, section: 3, offset: 0)]),
      plan.Chunk(name: ".bss", kind: abi.SHT_NOBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 1, address: 12288, offset: 9064, size: 16, pieces: []),
    ],
    segments: segments,
    addresses: [[null, 4096, 8192, null, 12288, null]],
    file_size: 9080,
    ordered: ordered,
    phdr_offset: 64,
  )
}

test the_three_stages_compose_the_whole_image {
  let resolution = fixture()
  let rules = symbols.Rules()
  for ordered in [false, true] {
    let layout = layout_of(ordered)
    for strip in [false, true] {
      for compression in [request.DebugPlain, request.DebugZlib(6)] {
        let whole = image.image(resolution, layout, request.Amd64, 4096, strip, compression: compression, rules: rules)?
        let relocated = image.relocate(resolution, layout, strip, rules, false)?
        let packed = image.pack_image(resolution, relocated, false, compression, false)?
        let assembled = image.serialize(resolution, packed, request.Amd64, 4096, strip, false, false, rules)?
        assert assembled == whole
      }
    }
  }
}

test the_stages_compose_for_binary_and_emit_relocs_outputs {
  let resolution = fixture()
  let rules = symbols.Rules()
  let layout = layout_of()
  let whole_binary = image.image(resolution, layout, request.Amd64, 4096, false, rules: rules, binary: true)?
  let relocated_binary = image.relocate(resolution, layout, false, rules, false)?
  let packed_binary = image.pack_image(resolution, relocated_binary, false, request.DebugPlain, true)?
  assert image.serialize(resolution, packed_binary, request.Amd64, 4096, false, false, false, rules)? == whole_binary
  let whole_relocs = image.image(resolution, layout, request.Amd64, 4096, false, rules: rules, emit_relocs: true)?
  let relocated_relocs = image.relocate(resolution, layout, false, rules, true)?
  let packed_relocs = image.pack_image(resolution, relocated_relocs, false, request.DebugPlain, false)?
  assert image.serialize(resolution, packed_relocs, request.Amd64, 4096, false, false, false, rules)? == whole_relocs
  assert relocated_relocs.tables != null
}

test relocate_lists_piece_bytes_and_skips_nobits_and_literal_chunks {
  let resolution = fixture()
  let layout = layout_of()
  let relocated = image.relocate(resolution, layout, false, symbols.Rules(), false)?
  assert relocated.pieces.len() == layout.chunks.len()
  assert relocated.pieces[0].len() == 1
  assert relocated.pieces[0][0].len() == 16
  assert relocated.pieces[2].len() == 1
  assert relocated.pieces[3].is_empty()
  assert relocated.tables == null
  let packed = image.pack_image(resolution, relocated, false, request.DebugPlain, false)?
  assert !packed.runs.is_empty()
  assert packed.content_end == 9064
  assert packed.binary == false
}

test relocate_refuses_strip_all_with_emit_relocs {
  match image.relocate(fixture(), layout_of(), true, symbols.Rules(), true) {
    Err(failure.LinkError.Unsupported {message: message, ..}) => assert "--strip-all may not be used with --emit-relocs" in message
    else => assert false, "stripping with --emit-relocs was accepted"
  }
}
