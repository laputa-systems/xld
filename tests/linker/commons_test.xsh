use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.linker.commons

pure null_symbol() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

pure common(name: Str, size: Int, align: Int, kind: Int) -> object.Symbol {
  object.Symbol(name: name, value: align, size: size, bind: abi.STB_GLOBAL, kind: kind, visibility: 0, place: object.Common)
}

pure unit(symbols: List[object.Symbol]) -> object.Object {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  object.Object(name: "a.o",  machine: request.Arm64,  sections: [empty],  symbols: object.columns_of_symbols(symbols),  first_global: 1,  relocations: object.columns_of_relocation_sections([[]]))
}

test thread_local_commons_land_in_a_tls_common_section {
  let data = common("x", 8, 4, 0)
  let thread = common("t", 16, 8, abi.STT_TLS)
  let part = commons.part([unit([null_symbol(), data, thread])], {})
  assert [section.name for section in part.sections] == [".common", ".tls_common"]
  let tls = part.sections[1]
  assert tls.kind == abi.SHT_NOBITS
  assert tls.flags.word_and(abi.SHF_TLS) != 0
  assert tls.align == 8
  assert tls.size == 16
  assert part.symbols[0].name == "x"
  assert part.symbols[0].place is object.InSection(0)
  assert part.symbols[1].name == "t"
  assert part.symbols[1].kind == abi.STT_TLS
  assert part.symbols[1].value == 0
  assert part.symbols[1].place is object.InSection(1)
  assert part.relocations == [[], []]
}

test only_thread_local_commons_need_no_common_section {
  let thread = common("t", 4, 4, abi.STT_TLS)
  let part = commons.part([unit([null_symbol(), thread])], {})
  assert [section.name for section in part.sections] == [".tls_common"]
  assert part.symbols[0].place is object.InSection(0)
}

test same_named_commons_merge_to_the_largest_size_and_alignment {
  let first = unit([null_symbol(), common("x", 4, 4, 0)])
  let second = unit([null_symbol(), common("x", 16, 8, 0)])
  let part = commons.part([first, second], {})
  assert part.sections.len() == 1
  assert part.sections[0].name == ".common"
  assert part.sections[0].size == 16
  assert part.sections[0].align == 8
  assert part.symbols.len() == 1
  assert part.symbols[0].size == 16
  assert part.symbols[0].value == 0
  assert part.symbols[0].place is object.InSection(0)
}
