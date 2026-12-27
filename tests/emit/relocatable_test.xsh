use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.elf.object as reader
use src.emit.digest
use src.emit.relocatable
use src.linker.packagemeta

const EXEC_ALLOC = 6
const R_PC32 = 2
const COMMON_INDEX = 65522

pure section(name: Str, kind: Int, flags: Int, align: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  section("", abi.SHT_NULL, 0, 1, b"")
}

pure symbol(name: Str, bind: Int, kind: Int, value: Int, size: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: value, size: size, bind: bind, kind: kind, visibility: 0, place: place)
}

pure nothing() -> object.Symbol {
  symbol("", abi.STB_LOCAL, 0, 0, 0, object.Undefined)
}

pure unit(name: Str, sections: List[object.Section], symbols: List[object.Symbol], first_global: Int, relocations: List[List[object.Relocation]], groups: List[object.Group]) -> object.Object {
  object.Object(name: name,  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections(relocations),  groups: groups)
}

pure combined(units: List[object.Object]) -> Result[object.Object, failure.LinkError] {
  let written = relocatable.combine(units, request.Amd64, request.Limits())?
  reader.parse("out.o", written, request.Limits())
}

enum Outcome { Accepted, Unsupported, Duplicate, Other }

pure outcome(units: List[object.Object]) -> Outcome {
  match relocatable.combine(units, request.Amd64, request.Limits()) {
    Ok(_) => Accepted
    Err(failure.LinkError.Unsupported {..}) => Unsupported
    Err(failure.LinkError.Duplicate {..}) => Duplicate
    Err(_) => Other
  }
}

# Sections: 1 .text (16 bytes at 16), 2 .data (8 bytes at 8). Symbols: the section symbol of .data, `entry` in .text, `shared` common
# (8 bytes at 8), `elsewhere` undefined. A call in .text names `elsewhere`, a data reference names the section symbol.
pure first() -> object.Object {
  unit("a.o", [null_section(), section(".text", abi.SHT_PROGBITS, EXEC_ALLOC, 16, b"\x90".repeat(16)?), section(".data", abi.SHT_PROGBITS, 3, 8, b"\x01".repeat(8)?)], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, 0, object.InSection(2)),
    symbol("entry", abi.STB_GLOBAL, 2, 0, 16, object.InSection(1)),
    symbol("shared", abi.STB_GLOBAL, 1, 8, 8, object.Common),
    symbol("elsewhere", abi.STB_GLOBAL, 0, 0, 0, object.Undefined),
  ], 2, [[], [object.Relocation(offset: 1, kind: R_PC32, symbol: 4, addend: -4), object.Relocation(offset: 8, kind: R_PC32, symbol: 1, addend: 2)], []], [])
}

# The same sections with other sizes. `elsewhere` is defined in .text after 4 bytes, and `shared` is a larger common symbol.
pure second() -> object.Object {
  unit("b.o", [null_section(), section(".text", abi.SHT_PROGBITS, EXEC_ALLOC, 4, b"\xcc".repeat(8)?), section(".data", abi.SHT_PROGBITS, 3, 8, b"\x02".repeat(24)?)], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, 0, object.InSection(2)),
    symbol("buffer", abi.STB_LOCAL, 1, 8, 4, object.InSection(2)),
    symbol("elsewhere", abi.STB_GLOBAL, 2, 4, 4, object.InSection(1)),
    symbol("shared", abi.STB_GLOBAL, 1, 16, 16, object.Common),
  ], 3, [[], [object.Relocation(offset: 0, kind: R_PC32, symbol: 1, addend: 4), object.Relocation(offset: 4, kind: R_PC32, symbol: 2, addend: 0)], []], [])
}

pure find(unit: object.Object, name: Str) -> Int {
  for index, section in unit.sections {
    if section.name == name { return index }
  }
  -1
}

pure named(unit: object.Object, name: Str) -> object.Symbol {
  let table = unit.symbols
  for index in range(object.symbol_count(table)) {
    if table.names[index] == name { return object.symbol_at(table, index) }
  }
  nothing()
}

test concatenates_sections_at_their_alignment {
  let out = combined([first(), second()])?
  let text = out.sections[find(out, ".text")]
  assert text.size == 24
  assert text.align == 16
  assert text.data == bytes.concat([b"\x90".repeat(16)?, b"\xcc".repeat(8)?])
  let data = out.sections[find(out, ".data")]
  assert data.size == 32
  assert data.data == bytes.concat([b"\x01".repeat(8)?, b"\x02".repeat(24)?])
}

test keeps_relocations_and_adjusts_section_symbol_addends {
  let out = combined([first(), second()])?
  let text = find(out, ".text")
  let data = find(out, ".data")
  # Output symbols: 0 null, 1 .text, 2 .data, then buffer, then entry, shared, elsewhere.
  assert object.symbol_kind(out.symbols, 2) == abi.STT_SECTION
  assert object.symbol_place(out.symbols, 2) == object.InSection(data)
  assert out.first_global == 4
  assert object.symbol_name(out.symbols, 4) == "entry"
  let calls = out.relocations[text]
  assert object.relocation_count(calls) == 4
  assert object.relocation_at(calls, 0) == object.Relocation(offset: 1, kind: R_PC32, symbol: 6, addend: -4)
  assert object.relocation_at(calls, 1) == object.Relocation(offset: 8, kind: R_PC32, symbol: 2, addend: 2)
  # b.o's .text starts at 16 and its .data at 8, so section symbol addends grow by 8; `buffer` moves in the symbol table.
  assert object.relocation_at(calls, 2) == object.Relocation(offset: 16, kind: R_PC32, symbol: 2, addend: 12)
  assert object.relocation_at(calls, 3) == object.Relocation(offset: 20, kind: R_PC32, symbol: 3, addend: 0)
}

test resolves_names_across_objects {
  let out = combined([first(), second()])?
  let text = find(out, ".text")
  let buffer = named(out, "buffer")
  assert buffer.bind == abi.STB_LOCAL
  assert buffer.value == 16
  assert buffer.place == object.InSection(find(out, ".data"))
  let defined = named(out, "elsewhere")
  assert defined.place == object.InSection(text)
  assert defined.value == 20
  assert defined.bind == abi.STB_GLOBAL
}

test an_absolute_section_symbol_keeps_its_value_and_addend {
  let one = unit("a.o", [null_section(), section(".data", abi.SHT_PROGBITS, 3, 8, b"\0".repeat(8)?)], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 34, 0, object.Absolute),
    symbol("ptr", abi.STB_GLOBAL, 1, 0, 8, object.InSection(1)),
  ], 2, [[], [object.Relocation(offset: 0, kind: 1, symbol: 1, addend: 8)]], [])
  let out = combined([one])?
  let data = find(out, ".data")
  let relocations = out.relocations[data]
  let symbol_index = object.relocation_symbol(relocations, 0)
  assert object.symbol_kind(out.symbols, symbol_index) == abi.STT_SECTION
  assert object.symbol_place(out.symbols, symbol_index) == object.Absolute
  assert object.symbol_value(out.symbols, symbol_index) == 34
  assert object.relocation_addend(relocations, 0) == 8
}

test an_absolute_symbol_above_2_63_round_trips {
  let base = first()
  let marker = symbol("max", abi.STB_GLOBAL, 0, -1, 0, object.Absolute)
  let out = combined([{...base, symbols: object.concat_symbols(base.symbols, object.columns_of_symbols([marker]))}])?
  let max = named(out, "max")
  assert max.place is object.Absolute
  assert max.value == -1
}

test common_symbols_stay_common_with_the_largest_size_and_alignment {
  let out = combined([first(), second()])?
  let shared = named(out, "shared")
  assert shared.place is object.Common
  assert shared.size == 16
  assert shared.value == 16
}

test the_same_objects_give_the_same_bytes {
  let one = relocatable.combine([first(), second()], request.Amd64, request.Limits())?
  let two = relocatable.combine([first(), second()], request.Amd64, request.Limits())?
  assert one == two
}

# Sections: 1 .text.f in a group named by the weak `f`, 2 the group.
pure grouped(name: Str, dropped_reference: Bool) -> object.Object {
  let text = object.Section(name: ".text.f", kind: abi.SHT_PROGBITS, flags: EXEC_ALLOC + abi.SHF_GROUP, align: 1, entry_size: 0, size: 4, link: 0, info: 0, data: b"\xc3\xc3\xc3\xc3")
  let group = object.Section(name: ".group", kind: abi.SHT_GROUP, flags: 0, align: 4, entry_size: 4, size: 8, link: 0, info: 2, data: b"\x01\0\0\0\x01\0\0\0")
  let data = section(".data", abi.SHT_PROGBITS, 3, 8, b"\0".repeat(8)?)
  let reference = if dropped_reference { [object.Relocation(offset: 0, kind: 1, symbol: 1, addend: 0)] } else { [] }
  unit(name, [null_section(), text, group, data], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, 0, object.InSection(1)),
    symbol("f", abi.STB_WEAK, 2, 0, 4, object.InSection(1)),
  ], 2, [[], [], [], reference], [object.Group(signature: "f", comdat: true, members: [1])])
}

test keeps_one_comdat_group_per_signature {
  let out = combined([grouped("a.o", false), grouped("b.o", false)])?
  assert out.groups == [object.Group(signature: "f", comdat: true, members: [find(out, ".text.f")])]
  assert out.sections[find(out, ".text.f")].flags.word_and(abi.SHF_GROUP) != 0
  assert named(out, "f").place == object.InSection(find(out, ".text.f"))
  # The null section, .text.f, .data, .group, .symtab, .strtab and .shstrtab.
  assert out.sections.len() == 7
}

test a_relocation_against_a_dropped_group_is_refused_by_name {
  assert outcome([grouped("a.o", false), grouped("b.o", true)]) == Unsupported
  assert outcome([grouped("a.o", true), grouped("b.o", false)]) == Accepted
}

test two_strong_definitions_are_refused {
  assert outcome([first(), first()]) == Duplicate
}

test build_id_and_package_notes_lead_the_output {
  let metadata = bytes.from_text("{\"foo\":\"bar\"}")
  let written = relocatable.combine([first()], request.Amd64, request.Limits(), build_id: request.Hex(b"\xde\xad\xbe\xef"), package_metadata: metadata)?
  let out = reader.parse("out.o", written, request.Limits())?
  assert out.sections[1].name == ".note.gnu.build-id"
  assert out.sections[1].kind == abi.SHT_NOTE
  assert out.sections[1].data == bytes.concat([b"\x04\0\0\0\x04\0\0\0\x03\0\0\0GNU\0", b"\xde\xad\xbe\xef"])
  assert out.sections[2].name == ".note.package"
  assert out.sections[2].data == packagemeta.part(metadata).sections[0].data
  assert out.sections[3].name == ".text"
  # Both notes have section symbols, and the symbols after them carry the shifted indices.
  assert object.symbol_kind(out.symbols, 1) == abi.STT_SECTION
  assert object.symbol_place(out.symbols, 1) == object.InSection(1)
  assert object.symbol_place(out.symbols, 2) == object.InSection(2)
  assert object.symbol_place(out.symbols, 3) == object.InSection(3)
  assert named(out, "entry").place == object.InSection(3)
}

test a_hashed_build_id_is_the_digest_of_the_zeroed_output {
  let zeroed = relocatable.combine([first()], request.Amd64, request.Limits(), build_id: request.Hex(bytes.zero(20)?))?
  let hashed = relocatable.combine([first()], request.Amd64, request.Limits(), build_id: request.Sha1)?
  let before = reader.parse("zero.o", zeroed, request.Limits())?
  assert before.sections[1].data[16..36] == bytes.zero(20)?
  let out = reader.parse("hashed.o", hashed, request.Limits())?
  assert out.sections[1].data[16..36].hex() == zeroed.sha1().hex()
}

test a_uuid_comes_from_the_random_bytes {
  let random = bytes.from_ints([n + 160 for n in range(16)])?
  let zeroed = relocatable.combine([first()], request.Amd64, request.Limits(), build_id: request.Hex(bytes.zero(20)?))?
  let written = relocatable.combine([first()], request.Amd64, request.Limits(), build_id: request.Uuid, random: random)?
  let out = reader.parse("out.o", written, request.Limits())?
  assert out.sections[1].data[16..32] == digest.note_bytes(request.Uuid, zeroed, random)?
}

# Sections: 0 null, 1 .text.f (group member), 2 .group (signature symbol 2 is a local symbol in the group section).
pure local_signature_group() -> object.Object {
  let text = section(".text.f", abi.SHT_PROGBITS, EXEC_ALLOC + abi.SHF_GROUP, 1, b"\xc3\xc3\xc3\xc3")
  let group = object.Section(name: ".group", kind: abi.SHT_GROUP, flags: 0, align: 4, entry_size: 4, size: 8, link: 0, info: 2, data: b"\x01\0\0\0\x01\0\0\0")
  unit("a.o", [null_section(), text, group], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, 0, object.InSection(1)),
    symbol("f", abi.STB_LOCAL, 0, 0, 0, object.InSection(2)),
  ], 3, [[], [], []], [object.Group(signature: "f", comdat: true, members: [1])])
}

test a_local_group_signature_symbol_stays_absolute_and_names_the_group {
  let out = combined([local_signature_group()])?
  let signature = named(out, "f")
  assert signature.place is object.Absolute
  assert out.groups == [object.Group(signature: "f", comdat: true, members: [find(out, ".text.f")])]
}

test a_symver_default_suffix_is_written_on_the_global_symbol {
  let base = first()
  let versioned = {...symbol("foo", abi.STB_GLOBAL, 2, 8, 4, object.InSection(1)), suffix: "@@V3"}
  let reference = symbol("foo", abi.STB_GLOBAL, 0, 0, 0, object.Undefined)
  let out = combined([{...base, symbols: object.concat_symbols(base.symbols, object.columns_of_symbols([versioned, reference]))}])?
  assert named(out, "foo@@V3").place == object.InSection(find(out, ".text"))
  assert named(out, "foo").name == ""
}

test undefined_references_that_disagree_on_tls_are_refused {
  let plain = unit("a.o", [null_section()], [nothing(), symbol("foo", abi.STB_GLOBAL, 0, 0, 0, object.Undefined)], 1, [[]], [])
  let tls = unit("c.o", [null_section()], [nothing(), symbol("foo", abi.STB_GLOBAL, abi.STT_TLS, 0, 0, object.Undefined)], 1, [[]], [])
  match relocatable.combine([plain, tls], request.Amd64, request.Limits()) {
    Ok(_) => assert false, "mixed TLS references were accepted"
    Err(failure.LinkError.Report {lines: lines, ..}) => assert lines[0].starts_with("TLS attribute mismatch: foo"), lines[0]
    Err(_) => assert false, "wrong failure for mixed TLS references"
  }
}

test relocatable_merge_sections_merges_prefix_names {
  let empty = null_section()
  let foo = section(".text.foo", abi.SHT_PROGBITS, EXEC_ALLOC, 1, b"\x90".repeat(4)?)
  let bar = section(".text.bar", abi.SHT_PROGBITS, EXEC_ALLOC, 1, b"\xcc".repeat(4)?)
  let one = unit("a.o", [empty, foo, bar], [nothing()], 1, [[], [], []], [])
  let merged = combined_with([one], true)?
  assert find(merged, ".text.foo") == -1
  assert find(merged, ".text.bar") == -1
  assert find(merged, ".text") >= 0
  let separate = combined([one])?
  assert find(separate, ".text.foo") >= 0
  assert find(separate, ".text.bar") >= 0
}

pure combined_with(units: List[object.Object], merge_sections: Bool) -> Result[object.Object, failure.LinkError] {
  let written = relocatable.combine(units, request.Amd64, request.Limits(), merge_sections: merge_sections)?
  reader.parse("out.o", written, request.Limits())
}

# GCC puts the group signature in a local NOTYPE symbol whose section is the group section itself.
pure typed_group(name: Str) -> object.Object {
  let text = object.Section(name: ".text.f", kind: abi.SHT_PROGBITS, flags: EXEC_ALLOC + abi.SHF_GROUP, align: 1, entry_size: 0, size: 4, link: 0, info: 0, data: b"\xc3\xc3\xc3\xc3")
  let group = object.Section(name: ".group", kind: abi.SHT_GROUP, flags: 0, align: 4, entry_size: 4, size: 8, link: 0, info: 2, data: b"\x01\0\0\0\x01\0\0\0")
  unit(name, [null_section(), text, group], [
    nothing(),
    symbol("", abi.STB_LOCAL, abi.STT_SECTION, 0, 0, object.InSection(1)),
    symbol("wi.1", abi.STB_LOCAL, 0, 0, 0, object.InSection(2)),
  ], 3, [[], [], []], [object.Group(signature: "wi.1", comdat: true, members: [1])])
}

test a_group_signature_symbol_in_the_group_section_stays {
  let out = combined([typed_group("a.o")])?
  let signature = named(out, "wi.1")
  assert signature.place is object.Absolute
  assert signature.value == 0
  assert out.groups == [object.Group(signature: "wi.1", comdat: true, members: [find(out, ".text.f")])]
}
