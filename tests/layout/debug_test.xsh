use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.layout.discard
use src.reloc.apply
use src.resolve.symbols

const R_X86_64_64 = 1
const R_X86_64_32 = 10
const LIMITS = request.Limits()

pure section(name: Str, kind: Int, flags: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 1, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure symbol(name: Str, bind: Int, place: object.Place, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

pure zeros() -> Bytes {
  bytes.from_ints([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) ?? b""
}

# Sections: 1 .text, 2 .debug_info, 3 .debug_loc, 4 a discarded one, 5 .debug_ranges, 6 .comment.
# The symbols: 1 main in .text at 4, 2 gone in the discarded section, 3 the .debug_info section, 4 the .text section.
pure fixture() -> object.Object {
  let relocations = [
    [],
    [],
    [
      object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 1, addend: 2),
      object.Relocation(offset: 8, kind: R_X86_64_64, symbol: 2, addend: 7),
    ],
    [object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 2, addend: 0)],
    [],
    [
      object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 2, addend: 0),
      object.Relocation(offset: 8, kind: R_X86_64_32, symbol: 2, addend: 5),
    ],
    [object.Relocation(offset: 4, kind: R_X86_64_32, symbol: 3, addend: 3)],
  ]
  object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, zeros()),
      section(".debug_info", abi.SHT_PROGBITS, 0, zeros()),
      section(".debug_loc", abi.SHT_PROGBITS, 0, zeros()),
      section(".text.gone", abi.SHT_NULL, abi.SHF_ALLOC, b""),
      section(".debug_ranges", abi.SHT_PROGBITS, 0, zeros()),
      section(".comment", abi.SHT_PROGBITS, 0, zeros()),
    ], 
    symbols: object.columns_of_symbols([
      symbol("", abi.STB_LOCAL, object.Undefined, 0),
      symbol("main", abi.STB_GLOBAL, object.InSection(1), 4),
      symbol("gone", abi.STB_GLOBAL, object.InSection(4), 0),
      symbol("", abi.STB_LOCAL, object.InSection(6), 0),
    ]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections(relocations), 
  )
}

pure laid_out(unit: object.Object) -> Result[plan.Layout, failure.LinkError] {
  let resolution = symbols.resolve([unit])?
  arrange.arrange(resolution, request.Amd64, LIMITS)
}

pure word(data: Bytes, at: Int, width: Int) -> Int {
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

test sections_that_are_not_loaded_follow_the_loaded_ones_outside_every_segment {
  let layout = laid_out(fixture())?
  let names = [chunk.name for chunk in layout.chunks]
  assert names == [".text", ".comment", ".debug_info", ".debug_loc", ".debug_ranges"], names.join(",")
  assert layout.addresses[0][2] == null
  assert layout.positions[0][2] == 0
  assert layout.positions[0][1] == null
  for chunk in layout.chunks |> where .name != ".text" {
    assert chunk.address == 0
    assert chunk.offset >= layout.segments[1].offset + layout.segments[1].file_size
  }
  for segment in layout.segments {
    assert segment.offset + segment.file_size <= layout.chunks[1].offset
  }
  assert layout.file_size == layout.chunks[4].offset + 16
}

test a_symbol_in_a_loaded_section_gives_a_debug_relocation_its_address_and_a_dead_one_its_tombstone {
  let unit = fixture()
  let resolution = symbols.resolve([unit])?
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  let text = layout.addresses[0][1] ?? -1
  let info = apply.relocated(resolution, layout, 0, 2)?
  assert word(info, 0, 8) == text + 4 + 2
  assert word(info, 8, 8) == 0
  let locations = apply.relocated(resolution, layout, 0, 3)?
  assert word(locations, 0, 8) == 1
  let ranges = apply.relocated(resolution, layout, 0, 5)?
  assert word(ranges, 0, 8) == 1
  # Only a 64-bit absolute relocation takes a tombstone. Any other takes S as 0.
  assert word(ranges, 8, 4) == 5
}

test a_symbol_in_a_section_that_is_not_loaded_resolves_to_its_offset_in_the_output_section {
  let unit = fixture()
  let resolution = symbols.resolve([unit])?
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  let comment = apply.relocated(resolution, layout, 0, 6)?
  assert word(comment, 4, 4) == 3 + (layout.positions[0][6] ?? -1)
}

test a_loaded_section_cannot_use_a_symbol_that_is_not_loaded {
  let resolution = symbols.resolve([fixture()])?
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  let site = plan.Site(object: 0, symbol: 3)
  assert arrange.symbol_address(resolution, layout, site) is Err(_)
  assert arrange.symbol_in_file(resolution, layout, site) is Ok(_)
}

test strip_debug_discards_debug_sections_and_their_relocations_only {
  let stripped = discard.strip_debug([fixture()])[0]
  assert [item.kind for item in stripped.sections] == [0, 1, 0, 0, 0, 0, 1]
  assert stripped.sections[2].size == 0
  assert object.relocation_count(stripped.relocations[2]) == 0
  assert object.relocation_count(stripped.relocations[5]) == 0
  assert object.relocation_count(stripped.relocations[6]) == 1
  assert stripped.symbols == fixture().symbols
  let layout = laid_out(stripped)?
  assert [chunk.name for chunk in layout.chunks] == [".text", ".comment"]
}
