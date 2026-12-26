use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.emit.image
use src.emit.sections
use src.emit.symbols as symtab
use src.layout.arrange
use src.layout.thunk_layout
use src.layout.thunks
use src.reloc.apply
use src.reloc.arm64
use src.resolve.symbols

const R_CALL26 = 283
const R_JUMP26 = 282
const EXEC = abi.SHF_ALLOC + abi.SHF_EXECINSTR
const MIB = 1048576
const LIMITS = request.Limits()

pure section(name: Str, kind: Int, align: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size) ?? b"" }
  object.Section(name: name, kind: kind, flags: EXEC, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  section("", abi.SHT_NULL, 1, 0)
}

pure local_symbol(name: Str, index: Int, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_FUNC, visibility: 0, place: object.InSection(index))
}

# Sections: 1 caller, 2 filler (NOBITS), 3 target. Symbol 0 is far in section 3.
pure fixture(filler: Int, relocations: List[object.Relocation]) -> object.Object {
  object.Object(
    name: "t.o", 
    machine: request.Arm64, 
    sections: [
      null_section(),
      section(".text.caller", abi.SHT_PROGBITS, 4, 4),
      section(".text.big", abi.SHT_NOBITS, 1, filler),
      section(".text.target", abi.SHT_PROGBITS, 4, 8),
    ], 
    symbols: object.columns_of_symbols([local_symbol("far", 3, 0)]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], relocations, [], []]), 
  )
}

pure call(kind: Int, symbol: Int, addend: Int) -> object.Relocation {
  object.Relocation(offset: 0, kind: kind, symbol: symbol, addend: addend)
}

pure laid_out(unit: object.Object) -> plan.Layout {
  let resolution = symbols.resolve([unit])?
  match arrange.arrange(resolution, request.Arm64, LIMITS) {
    Ok(layout) => layout
    Err(problem) => {
      assert false, problem.message
      plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0)
    }
  }
}

pure chunk(layout: plan.Layout, name: Str) -> plan.Chunk {
  let found = [candidate for candidate in layout.chunks if candidate.name == name]
  assert found.len() == 1, f"{name} is {found.len()} chunks"
  found[0]
}

test a_far_call_gets_a_thunk_entry_in_a_text_gap {
  let unit = fixture(140 * MIB, [call(R_CALL26, 0, 0)])
  let layout = laid_out(unit)
  let text = chunk(layout, ".text")
  assert layout.thunks.len() == 1, f"{layout.thunks.len()} thunks"
  let entry = layout.thunks[0]
  assert entry.name == "far$thunk0", entry.name
  let caller = layout.addresses[0][1] ?? -1
  let target = layout.addresses[0][3] ?? -1
  assert target - caller > thunks.REACH, f"{target - caller}"
  assert entry.target == target, f"{entry.target} != {target}"
  assert entry.chunk == 0
  assert entry.offset % thunks.ENTRY_ALIGN == 0
  assert entry.address == text.address + entry.offset
  assert entry.address % 16 == 0
  assert entry.address - caller < thunks.REACH and caller - entry.address < thunks.REACH
  assert entry.bytes.len() == 12
  assert entry.bytes == (arm64.thunk_entry(entry.target, entry.address) ?? b""), "stub bytes differ from arm64.thunk_entry"
  assert text.align == 16
  let pieces = [piece.offset for piece in text.pieces]
  assert pieces == [0, entry.offset + 16, text.size - 8], [f"{offset}" for offset in pieces].join(",")
  assert pieces[1] == 32
}

test a_near_call_leaves_layout_and_bytes_unchanged {
  let unit = fixture(100, [call(R_CALL26, 0, 0)])
  let layout = laid_out(unit)
  let text = chunk(layout, ".text")
  assert layout.thunks.is_empty()
  assert [piece.offset for piece in text.pieces] == [0, 4, 104]
  assert text.size == 112
  assert text.align == 4
  let resolution = symbols.resolve([unit])?
  let before = bytes.zero(4) ?? b""
  let target = layout.addresses[0][3] ?? -1
  let place = layout.addresses[0][1] ?? -1
  let operands = relocation.Operands(symbol: target, addend: 0, place: place)
  let expected = arm64.encode(R_CALL26, before, operands) ?? b""
  let relocated = apply.relocated(resolution, layout, 0, 1)?
  assert relocated == expected
}

test a_call_to_an_offset_of_a_section_symbol_is_thunked {
  let unit = fixture(140 * MIB, [call(R_JUMP26, 0, 4)])
  let layout = laid_out(unit)
  assert layout.thunks.len() == 1
  let entry = layout.thunks[0]
  let target = layout.addresses[0][3] ?? -1
  assert entry.target == target + 4
  assert entry.name == "far$thunk0"
  let resolution = symbols.resolve([unit])?
  let place = layout.addresses[0][1] ?? -1
  let relocated = apply.relocated(resolution, layout, 0, 1)?
  let before = bytes.zero(4) ?? b""
  let expected = arm64.encode(R_JUMP26, before, relocation.Operands(symbol: entry.address, addend: 0, place: place)) ?? b""
  assert relocated == expected
}

test an_amd64_output_never_gets_thunks {
  let unit = {
    ...fixture(140 * MIB, [call(R_CALL26, 0, 0)]),
    machine: request.Amd64,
  }
  let resolution = symbols.resolve([unit])?
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  assert layout.thunks.is_empty()
}

test thunk_entry_encodes_adrp_add_and_br_x16 {
  let encoded = arm64.thunk_entry(268435456, 268435456) ?? b""
  assert [encoded.byte_at(index) ?? 0 for index in range(encoded.len())] == [16, 0, 0, 144, 16, 2, 0, 145, 0, 2, 31, 214]
  let far = arm64.thunk_entry(536870912, 268435456) ?? b""
  assert far.len() == 12
  assert far.slice(0, length: 4) == (bytes.from_ints([16, 0, 8, 144]) ?? b"")
  assert far.slice(4, length: 4) == (bytes.from_ints([16, 2, 0, 145]) ?? b"")
  assert far.slice(8, length: 4) == (bytes.from_ints([0, 2, 31, 214]) ?? b"")
}

test a_gap_is_filled_with_thunk_bytes_over_zero_padding {
  let stub = bytes.from_ints([65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76]) ?? b""
  let thunk = plan.Thunk(name: "far$thunk0", chunk: 0, offset: 8, address: 0, target: 0, bytes: stub)
  let layout = plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0, thunks: [thunk])
  let filled = thunk_layout.fill_gap(layout, 0, 0, 32)?
  assert filled.len() == 32
  assert filled.slice(8, length: 12) == stub
  assert filled.slice(0, length: 8) == (bytes.zero(8) ?? b"")
  assert filled.slice(20, length: 12) == (bytes.zero(12) ?? b"")
  let other = thunk_layout.fill_gap(layout, 1, 0, 32)?
  assert other == (bytes.zero(32) ?? b"")
}

test a_thunk_entry_is_reachable_from_its_call_and_the_nearest_is_chosen {
  let layout = plan.Layout(
    chunks: [],
    segments: [],
    addresses: [],
    file_size: 0,
    thunks: [
      plan.Thunk(name: "far$thunk0", chunk: 0, offset: 0, address: 4096, target: 1048576, bytes: b"0123456789ab"),
      plan.Thunk(name: "far$thunk0", chunk: 0, offset: 16, address: 1048576, target: 1048576, bytes: b"0123456789ab"),
    ],
  )
  assert thunk_layout.entry_for(layout, 4112, 1048576) == 4096
  assert thunk_layout.entry_for(layout, 1048608, 1048576) == 1048576
  assert thunk_layout.entry_for(layout, 0, 123) == null
}


pure cstr(data: Bytes, at: Int) -> Str {
  let end = data.find(b"\0", start: at) ?? data.len()
  data[at..end].utf8() ?? data[at..end].decode_lossy()
}

pure find_symbol(tables: sections.Tables, name: Str) -> Int {
  let count = tables.symtab.len() / 24
  for index in range(count) {
    let raw = tables.symtab.slice(index * 24, length: 24)
    let at = bytes.unpack_le(raw, 4) ?? 0
    if cstr(tables.strtab, at) == name { return index }
  }
  0 - 1
}

test thunk_symbol_is_a_local_function_in_the_text_section {
  let unit = fixture(140 * MIB, [call(R_CALL26, 0, 0)])
  let resolution = symbols.resolve([unit])?
  let layout = arrange.arrange(resolution, request.Arm64, LIMITS)?
  let tables = symtab.build(resolution, layout)?
  let index = find_symbol(tables, "far$thunk0")
  assert index >= 0
  assert index < tables.first_global
  let raw = tables.symtab.slice(index * 24, length: 24)
  assert (raw.byte_at(4) ?? 0) == abi.STB_LOCAL * 16 + abi.STT_FUNC
  assert (bytes.unpack_le(raw, 2, offset: 6) ?? -1) == layout.thunks[0].chunk + 1
  assert (bytes.unpack_le(raw, 8, offset: 8) ?? -1) == layout.thunks[0].address
  assert (bytes.unpack_le(raw, 8, offset: 16) ?? -1) == 0
  let filtered = symtab.build(resolution, layout, false, symtab.Rules(discard_all: true, retained: ["nothing"]))?
  assert find_symbol(filtered, "far$thunk0") >= 0
}

test the_image_writes_thunk_stub_bytes_into_the_gap_between_pieces {
  let first = section(".text.a", abi.SHT_PROGBITS, 4, 4)
  let second = section(".text.b", abi.SHT_PROGBITS, 4, 4)
  let unit = object.Object(name: "t.o",  machine: request.Arm64,  sections: [null_section(), first, second],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], []]))
  let resolution = symbols.resolve([unit])?
  let stub = bytes.from_ints([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]) ?? b""
  let thunk = plan.Thunk(name: "far$thunk0", chunk: 0, offset: 4, address: 128 + 4, target: 128 + 16, bytes: stub)
  let chunk = plan.Chunk(
    name: ".text", kind: abi.SHT_PROGBITS, flags: EXEC, align: 16, address: 2097152, offset: 128, size: 20,
    pieces: [plan.Piece(object: 0, section: 1, offset: 0), plan.Piece(object: 0, section: 2, offset: 16)],
  )
  let layout = plan.Layout(
    chunks: [chunk],
    segments: [],
    addresses: [[null, 2097152, 2097168]],
    file_size: 148,
    positions: [[null, null, null]],
    thunks: [thunk],
  )
  let bytes_out = image.image(resolution, layout, request.Arm64, 2097152, true)?
  assert bytes_out.slice(128 + 4, length: 12) == stub
  assert bytes_out.slice(128, length: 4) == (bytes.zero(4) ?? b"")
}
