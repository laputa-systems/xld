use src.contracts.abi
use src.contracts.object
use src.contracts.request
use src.resolve.comdat

# Sections: 0 null, 1 .text (plain), 2 .text.f (group member), 3 .rela.text.f, 4 .debug_info, 5 .rela.debug_info, 6 .data (alloc, plain), 7 .rela.data.
# Symbols: 0 null, 1 local section symbol of .text.f, then globals f (in .text.f) and caller (in .text).
pure section(name: Str, kind: Int, flags: Int, info: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 1, entry_size: 0, size: 4, link: 0, info: info, data: b"abcd")
}

pure defined(name: Str, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 4, bind: abi.STB_WEAK, kind: 2, visibility: 0, place: place)
}

pure unit(name: Str, groups: List[object.Group]) -> object.Object {
  let null_symbol = object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined)
  let section_symbol = object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 3, visibility: 0, place: object.InSection(2))
  let to_local = object.Relocation(offset: 0, kind: 1, symbol: 1, addend: 8)
  let to_global = object.Relocation(offset: 0, kind: 1, symbol: 2, addend: 0)
  object.Object(
    name: name, 
    machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: 0, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      section(".text", abi.SHT_PROGBITS, 6, 0),
      section(".text.f", abi.SHT_PROGBITS, 6, 0),
      section(".rela.text.f", abi.SHT_RELA, 0, 2),
      section(".debug_info", abi.SHT_PROGBITS, 0, 0),
      section(".rela.debug_info", abi.SHT_RELA, 0, 4),
      section(".data", abi.SHT_PROGBITS, 3, 0),
      section(".rela.data", abi.SHT_RELA, 0, 6),
    ], 
    symbols: object.columns_of_symbols([null_symbol, section_symbol, defined("f", object.InSection(2)), defined("caller", object.InSection(1))]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [], [to_global], [], [to_local, to_global], [], [to_local], []]), 
    groups: groups, 
  )
}

pure grouped(signature: Str, comdat: Bool) -> object.Group {
  object.Group(signature: signature, comdat: comdat, members: [2, 3])
}

test the_first_group_of_a_signature_is_kept {
  let both = comdat.deduplicate([unit("a.o", [grouped("f", true)]), unit("b.o", [grouped("f", true)])])
  assert both[0] == unit("a.o", [grouped("f", true)])
  assert both[1].sections[2].kind == abi.SHT_NULL
  assert both[1].sections[2].size == 0
  assert both[1].sections[2].data == b""
  assert both[1].sections[3].kind == abi.SHT_NULL
  assert object.relocation_count(both[1].relocations[2]) == 0
  assert both[1].sections[1].kind == abi.SHT_PROGBITS
}

test symbols_in_a_discarded_section_become_undefined_and_others_stay {
  let both = comdat.deduplicate([unit("a.o", [grouped("f", true)]), unit("b.o", [grouped("f", true)])])
  assert object.symbol_place(both[0].symbols, 2) == object.InSection(2)
  assert object.symbol_place(both[1].symbols, 2) == object.Undefined
  assert object.symbol_bind(both[1].symbols, 2) == abi.STB_GLOBAL
  assert object.symbol_discarded_from(both[1].symbols, 2) == 0
  assert object.symbol_place(both[1].symbols, 3) == object.InSection(1)
  assert object.symbol_place(both[1].symbols, 1) == object.InSection(2)
}

test the_ignored_x86_thunk_linkonce_sections_are_dropped {
  let unit_with_thunk = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [
      object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b""),
      object.Section(name: ".gnu.linkonce.t.__x86.get_pc_thunk.bx", kind: abi.SHT_PROGBITS, flags: 6, align: 1, entry_size: 0, size: 1, link: 0, info: 0, data: b"x"),
      object.Section(name: ".gnu.linkonce.t.keep", kind: abi.SHT_PROGBITS, flags: 6, align: 1, entry_size: 0, size: 1, link: 0, info: 0, data: b"y"),
    ], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "", value: 0, size: 0, bind: 0, kind: 0, visibility: 0, place: object.Undefined),
      object.Symbol(name: "__x86.get_pc_thunk.bx", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
    ]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let kept = comdat.deduplicate([unit_with_thunk])
  assert kept[0].sections[1].kind == abi.SHT_NULL
  assert kept[0].sections[2].kind == abi.SHT_PROGBITS
  assert object.symbol_place(kept[0].symbols, 1) == object.Undefined
}

test groups_that_are_not_comdat_stay {
  let kept = comdat.deduplicate([unit("a.o", [grouped("f", false)]), unit("b.o", [grouped("f", false)])])
  assert kept[1] == unit("b.o", [grouped("f", false)])
}

test a_group_that_is_not_comdat_does_not_hide_a_comdat_group {
  let kept = comdat.deduplicate([unit("a.o", [grouped("f", false)]), unit("b.o", [grouped("f", true)])])
  assert kept[1] == unit("b.o", [grouped("f", true)])
}

test different_signatures_both_stay {
  let kept = comdat.deduplicate([unit("a.o", [grouped("f", true)]), unit("b.o", [grouped("g", true)])])
  assert kept[1] == unit("b.o", [grouped("g", true)])
}

test the_first_in_input_order_wins_among_three_and_inside_one_object {
  let all = comdat.deduplicate([unit("a.o", [grouped("g", true)]), unit("b.o", [grouped("f", true), grouped("g", true)]), unit("c.o", [grouped("f", true)])])
  assert all[0].sections[2].kind == abi.SHT_PROGBITS
  assert all[1].sections[2].kind == abi.SHT_NULL
  assert all[2].sections[2].kind == abi.SHT_NULL
  let twice = comdat.deduplicate([unit("a.o", [grouped("f", true), grouped("f", true)])])
  assert twice[0].sections[2].kind == abi.SHT_NULL
}

test a_reference_to_a_local_symbol_of_a_discarded_section_is_zero_in_debug_sections_only {
  let both = comdat.deduplicate([unit("a.o", [grouped("f", true)]), unit("b.o", [grouped("f", true)])])
  let debug = both[1].relocations[4]
  assert object.relocation_at(debug, 0) == object.Relocation(offset: 0, kind: 1, symbol: 0, addend: 8)
  assert object.relocation_symbol(debug, 1) == 2
  assert object.relocation_symbol(both[1].relocations[6], 0) == 1
}

test every_group_section_is_discarded_and_other_sections_of_a_kept_group_stay {
  let with_group = {...unit("a.o", [grouped("f", true)]), sections: unit("a.o", []).sections + [section(".group", abi.SHT_GROUP, 0, 2)], relocations: unit("a.o", []).relocations + [object.empty_relocations()]}
  let kept = comdat.deduplicate([with_group])
  assert kept[0].sections[8].kind == abi.SHT_NULL
  assert kept[0].sections[2].kind == abi.SHT_PROGBITS
  assert kept[0].sections[3].kind == abi.SHT_RELA
}

test an_object_with_no_groups_is_returned_unchanged {
  assert comdat.deduplicate([unit("a.o", []), unit("b.o", [])]) == [unit("a.o", []), unit("b.o", [])]
}

test gcc_debug_macro_groups_are_all_kept {
  let all = comdat.deduplicate([unit("a.o", [grouped("wm4.a.h.23", true)]), unit("b.o", [grouped("wm4.a.h.23", true)])])
  assert all[0].sections[2].kind == abi.SHT_PROGBITS
  assert all[1].sections[2].kind == abi.SHT_PROGBITS
  assert all[1].sections[3].kind == abi.SHT_RELA
  assert all[0].sections[0].kind == abi.SHT_NULL
  assert all[1].sections[0].kind == abi.SHT_NULL
}

test debug_macro_groups_are_never_uniquified {
  let both = comdat.deduplicate([unit("a.o", [grouped("wm4.a.h", true)]), unit("b.o", [grouped("wm4.a.h", true)])])
  assert both[0].sections[2].kind == abi.SHT_PROGBITS
  assert both[1].sections[2].kind == abi.SHT_PROGBITS
  assert both[1].sections[3].kind == abi.SHT_RELA
}
