use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.linker.got
use src.reloc.amd64
use src.reloc.arm64

const GOTPCREL = 9
const GOTOFF64 = 25
const GOTPC32 = 26
const GOTPCREL64 = 28
const GOTPCRELX = 41
const REX_GOTPCRELX = 42
const CODE_4_GOTPCRELX = 43
const PC32 = 2

pure section(name: Str) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 1, entry_size: 0, size: 64, link: 0, info: 0, data: b"")
}

pure symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 4, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

pure reloc(offset: Int, kind: Int, target: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: target, addend: -4)
}

# Symbol 0 is the null symbol, then the locals, then the globals.
pure unit(name: Str, symbols: List[object.Symbol], first_global: Int, entries: List[object.Relocation]) -> object.Object {
  object.Object(name: name,  machine: request.Amd64,  sections: [section(""), section(".text")],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections([[], entries]))
}

pure null_symbol() -> object.Symbol {
  symbol("", abi.STB_LOCAL, object.Absolute)
}

test slots_are_shared_and_follow_first_reference {
  let first = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined), symbol("h", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, REX_GOTPCRELX, 2), reloc(8, GOTPCREL, 1), reloc(16, GOTPCRELX, 2)])
  let second = unit("b.o", [null_symbol(), symbol("h", abi.STB_GLOBAL, object.Undefined), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTPCREL, 1), reloc(8, GOTPCREL, 2)])
  let slots = got.slots([first, second], request.Amd64)
  assert slots.len() == 2
  assert (slots.get("g:h") ?? -1) == 0
  assert (slots.get("g:g") ?? -1) == 1
  let part = got.part([first, second], {}, request.Amd64)
  assert part.sections.len() == 1
  assert part.sections[0].name == ".got"
  assert part.sections[0].size == 16
  assert part.sections[0].data.len() == 16
  assert [symbol.name for symbol in part.symbols] == ["h", "g", "_GLOBAL_OFFSET_TABLE_"]
  assert part.relocations == [[object.Relocation(offset: 0, kind: 1, symbol: 0, addend: 0), object.Relocation(offset: 8, kind: 1, symbol: 1, addend: 0)]]
}

test local_symbol_and_global_of_the_same_name_do_not_share_a_slot {
  let first = unit("a.o", [null_symbol(), symbol("x", abi.STB_LOCAL, object.InSection(1)), symbol("x", abi.STB_GLOBAL, object.Undefined)], 2, [reloc(0, GOTPCREL, 1), reloc(8, GOTPCREL, 2)])
  let second = unit("b.o", [null_symbol(), symbol("x", abi.STB_LOCAL, object.InSection(1))], 2, [reloc(0, GOTPCREL, 1)])
  let slots = got.slots([first, second], request.Amd64)
  assert slots.len() == 3
  assert (slots.get("l:0:1") ?? -1) == 0
  assert (slots.get("g:x") ?? -1) == 1
  assert (slots.get("l:1:1") ?? -1) == 2
  let part = got.part([first, second], {}, request.Amd64)
  assert part.symbols[0].bind == abi.STB_LOCAL
  assert part.symbols[0].place is object.InObject(_, _)
  assert part.symbols[1].bind == abi.STB_WEAK
  assert part.symbols[1].place is object.Undefined
  assert part.symbols[2].place is object.InObject(_, _)
}

test code_4_got_load_still_reserves_a_slot {
  let unit = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, CODE_4_GOTPCRELX, 1)])
  assert (got.slots([unit], request.Amd64).get("g:g") ?? -1) == 0
}

test no_slot_reference_means_no_table {
  let plain = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, PC32, 1), reloc(8, 4, 1)])
  let part = got.part([plain], {}, request.Amd64)
  assert part.sections.is_empty()
  assert part.symbols.is_empty()
  assert got.slots([plain], request.Amd64).is_empty()
}

test relocations_in_sections_that_are_not_loaded_make_no_slot {
  var debug = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTPCREL, 1)])
  debug.sections[1] = {...debug.sections[1], flags: 0}
  assert got.slots([debug], request.Amd64).is_empty()
}

test table_address_alone_reserves_a_slot_and_defines_the_table_symbol {
  let offsets = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTOFF64, 1)])
  let part = got.part([offsets], {}, request.Amd64)
  assert part.sections[0].size == 8
  assert part.relocations == [[]]
  assert part.symbols.len() == 1
  assert part.symbols[0].name == "_GLOBAL_OFFSET_TABLE_"
  assert part.symbols[0].place is object.ChunkStart(".got")
  let named = unit("a.o", [null_symbol(), symbol("_GLOBAL_OFFSET_TABLE_", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTPC32, 1)])
  assert got.part([named], {}, request.Amd64).symbols.len() == 1
}

test an_object_that_defines_the_table_symbol_keeps_it {
  let offsets = unit("a.o", [null_symbol(), symbol("_GLOBAL_OFFSET_TABLE_", abi.STB_GLOBAL, object.InSection(1))], 1, [reloc(0, GOTPC32, 1)])
  var sites: Map[plan.Site] = {}
  sites["_GLOBAL_OFFSET_TABLE_"] = plan.Site(object: 0, symbol: 1)
  assert got.part([offsets], sites, request.Amd64).symbols.is_empty()
}

test a_dynamic_x86_64_output_places_the_table_symbol_at_the_plt_got {
  let offsets = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTOFF64, 1)])
  let part = got.part([offsets], {}, request.Amd64, true)
  assert part.symbols[0].name == "_GLOBAL_OFFSET_TABLE_"
  assert part.symbols[0].place is object.ChunkStart(".got.plt")
  let arm_unit = {...offsets, machine: request.Arm64, relocations: object.columns_of_relocation_sections([[], [reloc(0, 311, 1)]])}
  let arm = got.part([arm_unit], {}, request.Arm64, true)
  assert arm.symbols[1].place is object.ChunkStart(".got")
}

test the_got_offset_base_and_the_slot_table_have_different_addresses_on_dynamic_x86_64 {
  let user = unit("a.o", [null_symbol(), symbol("g", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOTOFF64, 1)])
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let got_section = object.Section(name: ".got", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 8, size: 8, link: 0, info: 0, data: b"")
  let gotplt_section = object.Section(name: ".got.plt", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, entry_size: 0, size: 8, link: 0, info: 0, data: b"")
  let linker = object.Object(name: "<linker>",  machine: request.Amd64,  sections: [empty, got_section, gotplt_section],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], []]))
  let layout = plan.Layout(chunks: [], segments: [], addresses: [[null, null], [null, 4096, 8192]], file_size: 0)
  let dynamic = plan.Resolution(objects: [user, linker], sites: {}, slots: {"g:g": 0}, output_kind: request.Pie)
  assert got.base(dynamic, layout)? == 8192
  assert got.slot_address(dynamic, layout, 0, 1)? == 4096
  let fixed = {...dynamic, output_kind: request.Static}
  assert got.base(fixed, layout)? == 4096
  let arm = {...dynamic, objects: [user, {...linker, machine: request.Arm64}], output_kind: request.Pie}
  assert got.base(arm, layout)? == 4096
}

test processors_say_what_s_stands_for {
  assert amd64.reference(GOTPCREL) is relocation.Slot
  assert amd64.reference(GOTPCRELX) is relocation.Slot
  assert amd64.reference(REX_GOTPCRELX) is relocation.Slot
  assert amd64.reference(CODE_4_GOTPCRELX) is relocation.Slot
  assert amd64.reference(GOTPCREL64) is relocation.Slot
  assert amd64.reference(GOTPC32) is relocation.GotBase
  assert amd64.reference(GOTOFF64) is relocation.GotOffset
  assert amd64.reference(4) is relocation.Address
  assert amd64.reference(PC32) is relocation.Address
  assert arm64.reference(311) is relocation.Slot
  assert arm64.reference(312) is relocation.Slot
  assert arm64.reference(309) is relocation.Slot
  assert arm64.reference(275) is relocation.Address
}

pure field(kind: Int, size: Int, symbol: Int, addend: Int, place: Int) -> Str {
  let before = bytes.zero(size)?
  match amd64.encode(kind, before, relocation.Operands(symbol: symbol, addend: addend, place: place)) {
    Ok(bytes_out) => bytes_out.hex()
    Err(error) => error.message
  }
}

test slot_relative_amd64_fields {
  # S is the slot at 0x401010, P is 0x401000, A is -4: 0x401010 - 4 - 0x401000 = 12.
  assert field(REX_GOTPCRELX, 4, 4198416, -4, 4198400) == "0c000000"
  assert field(GOTPCREL, 4, 4198416, -4, 4198400) == "0c000000"
  assert field(GOTPCREL64, 8, 4198400, 0, 4198416) == "f0ffffffffffffff"
  assert field(GOTPC32, 4, 4198416, -4, 4198400) == "0c000000"
  assert field(GOTOFF64, 8, -16, 0, 0) == "f0ffffffffffffff"
  assert field(GOTPCREL, 4, 8589934592, 0, 0) == "8589934592 does not fit: outside the signed range -2147483648..2147483647"
}

pure arm(kind: Int, symbol: Int, place: Int) -> Str {
  let before = bytes.from_ints([0, 0, 0, 144])?
  match arm64.encode(kind, before, relocation.Operands(symbol: symbol, addend: 0, place: place)) {
    Ok(bytes_out) => bytes_out.hex()
    Err(error) => error.message
  }
}

test got_forms_on_arm64_encode_like_the_forms_the_donor_recorded {
  assert arm(311, 268771328, 268435456) == arm(275, 268771328, 268435456)
  assert arm(312, 268771336, 0) == arm(286, 268771336, 0)
  assert arm(309, 268435496, 268435456) == arm(273, 268435496, 268435456)
  assert arm(312, 268771332, 0) == "4 is not a multiple of 8" or arm(312, 268771332, 0) == "268771332 is not a multiple of 8"
  assert arm(311, 268771328, 268435456) != arm(311, 268771328, 268439552)
}
