use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.linker.got

const GOT_PAGE = 311
const TP_PAGE = 541
const TP_LOAD = 542

pure symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 4, bind: bind, kind: abi.STT_TLS, visibility: 0, place: place)
}

pure reloc(offset: Int, kind: Int, target: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: target, addend: 0)
}

pure unit(symbols: List[object.Symbol], first_global: Int, entries: List[object.Relocation]) -> object.Object {
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, entry_size: 0, size: 64, link: 0, info: 0, data: b"")
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  object.Object(name: "a.o",  machine: request.Arm64,  sections: [empty, text],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections([[], entries]))
}

test a_thread_pointer_slot_is_filled_with_the_offset_not_the_address {
  let user = unit([symbol("", abi.STB_LOCAL, object.Absolute), symbol("x", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, TP_PAGE, 1), reloc(4, TP_LOAD, 1)])
  let slots = got.slots([user], request.Arm64)
  assert slots.len() == 1
  assert (slots.get("t:g:x") ?? -1) == 0
  let part = got.part([user], {}, request.Arm64)
  assert part.sections[0].size == 8
  assert part.relocations == [[object.Relocation(offset: 0, kind: 1030, symbol: 0, addend: 0)]]
}

test a_symbol_has_its_own_slot_for_the_address_and_for_the_offset {
  let user = unit([symbol("", abi.STB_LOCAL, object.Absolute), symbol("x", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(0, GOT_PAGE, 1), reloc(4, TP_PAGE, 1), reloc(8, GOT_PAGE, 1)])
  let slots = got.slots([user], request.Arm64)
  assert slots.len() == 2
  assert (slots.get("g:x") ?? -1) == 0
  assert (slots.get("t:g:x") ?? -1) == 1
  let part = got.part([user], {}, request.Arm64)
  assert part.relocations == [[object.Relocation(offset: 0, kind: 257, symbol: 0, addend: 0), object.Relocation(offset: 8, kind: 1030, symbol: 1, addend: 0)]]
}

test local_thread_symbols_have_slots_by_object_and_index {
  let user = unit([symbol("", abi.STB_LOCAL, object.Absolute), symbol("x", abi.STB_LOCAL, object.InSection(1))], 2, [reloc(0, TP_PAGE, 1)])
  assert (got.slots([user, user], request.Arm64).get("t:l:1:1") ?? -1) == 1
}

test an_amd64_load_that_is_not_a_move_keeps_a_slot_and_a_move_does_not {
  # mov x@gottpoff(%rip), %rax at 0 and add y@gottpoff(%rip), %rax at 7.
  let code = bytes.from_ints([72, 139, 5, 0, 0, 0, 0, 72, 3, 5, 0, 0, 0, 0]) ?? b""
  let blank = unit([symbol("", abi.STB_LOCAL, object.Absolute), symbol("x", abi.STB_GLOBAL, object.Undefined), symbol("y", abi.STB_GLOBAL, object.Undefined)], 1, [reloc(3, 22, 1), reloc(10, 22, 2)])
  let user = {...blank, machine: request.Amd64, sections: [blank.sections[0], {...blank.sections[1], data: code, size: 14}]}
  assert got.slots([user], request.Amd64).len() == 1
  let part = got.part([user], {}, request.Amd64)
  assert part.symbols[0].name == "y"
  assert part.relocations == [[object.Relocation(offset: 0, kind: 18, symbol: 0, addend: 0)]]
}
