use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.resolve.icf
use src.resolve.symbols

const TEXT = abi.SHF_ALLOC + abi.SHF_EXECINSTR
const DATA = abi.SHF_ALLOC
const R_64 = 1
const CALL = 4
const SHT_LLVM_ADDRSIG = 1879002115

pure folded_for(objects: List[object.Object], wanted: request.Request) -> Result[icf.Folded, failure.LinkError] {
  let resolution = symbols.resolve(objects, allow_multiple: wanted.allow_multiple_definition or wanted.noinhibit_exec)?
  icf.fold(objects, wanted, resolution)
}

pure section(name: Str, kind: Int, flags: Int, data: Bytes, link: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 8, entry_size: 0, size: data.len(), link: link, info: 0, data: data)
}

pure code(name: Str, data: Bytes) -> object.Section {
  section(name, abi.SHT_PROGBITS, TEXT, data, 0)
}

pure data(name: Str, data: Bytes) -> object.Section {
  section(name, abi.SHT_PROGBITS, DATA, data, 0)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure nothing() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

pure section_symbols(count: Int) -> List[object.Symbol] {
  [nothing()] + [object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InSection(index)) for index in range(1, count)]
}

pure global(name: Str, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)
}

pure reloc(offset: Int, symbol: Int, kind: Int, addend: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: addend)
}

pure unit(name: Str, sections: List[object.Section], globals: List[object.Symbol], relocations: List[List[object.Relocation]]) -> object.Object {
  let locals = section_symbols(sections.len())
  object.Object(name: name,  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols(locals + globals),  first_global: locals.len(),  relocations: object.columns_of_relocation_sections(relocations))
}

pure asked(mode: request.Icf) -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), entry: "_start", icf: mode)
}

pure kinds(folded: icf.Folded, object_index: Int) -> List[Int] {
  [section.kind for section in folded.objects[object_index].sections]
}

pure pair(a: Str, b: Str) -> List[Str] {
  [a, b]
}

pure le(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b""
  }
}

# A CIE as compilers write it for x86-64: version 1, "zR", pointers pc-relative 4-byte.
const CIE = b"\x14\0\0\0\0\0\0\0\x01zR\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"

pure fde(distance: Int, range: Int, tail: Bytes) -> Bytes {
  bytes.concat([b"\x10\0\0\0", le(distance), b"\0\0\0\0", le(range), tail])
}

test equal_call_chains_fold_pair_by_pair {
  let leaf = b"\xb8\x01\0\0\0\xc3"
  let caller = b"\x90\x90\x90\x90\x90\x90"
  let first = unit("a.o", [null_section(), code(".text.a1", caller), code(".text.a2", leaf)], [global("a1", object.InSection(1)), global("a2", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], []])
  let second = unit("b.o", [null_section(), code(".text.b1", caller), code(".text.b2", leaf)], [global("b1", object.InSection(1)), global("b2", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], []])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.len() == 2
  assert folded.groups[0].leader == "a.o:(.text.a1)"
  assert folded.groups[0].members == ["b.o:(.text.b1)"]
  assert folded.groups[1].leader == "a.o:(.text.a2)"
  assert folded.groups[1].members == ["b.o:(.text.b2)"]
  assert kinds(folded, 1) == [0, 0, 0]
  assert object.relocation_count(folded.objects[1].relocations[1]) == 0
  let symbols = folded.objects[1].symbols
  assert object.symbol_name(symbols, 3) == "b1" and object.symbol_place(symbols, 3) == object.InObject(0, 1)
  assert object.symbol_name(symbols, 4) == "b2" and object.symbol_place(symbols, 4) == object.InObject(0, 2)
  assert kinds(folded, 0) == [0, 1, 1]
}

test mutual_recursion_between_equal_functions_folds {
  let ping = b"\x90\x90\x90\x90\x90\x90"
  let pong = b"\xb8\x03\0\0\0\xc3"
  let first = unit("a.o", [null_section(), code(".text.ping", ping), code(".text.pong", pong)], [global("ping", object.InSection(1)), global("pong", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], [reloc(0, 3, CALL, -4)]])
  let second = unit("b.o", [null_section(), code(".text.other_ping", ping), code(".text.other_pong", pong)], [global("other_ping", object.InSection(1)), global("other_pong", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], [reloc(0, 3, CALL, -4)]])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.len() == 2
  assert pair(folded.groups[0].leader, folded.groups[0].members[0]) == pair("a.o:(.text.ping)", "b.o:(.text.other_ping)")
  assert pair(folded.groups[1].leader, folded.groups[1].members[0]) == pair("a.o:(.text.pong)", "b.o:(.text.other_pong)")
}

test equal_code_with_different_targets_does_not_fold {
  let caller = b"\x90\x90\x90\x90\x90\x90"
  let first = unit("a.o", [null_section(), code(".text.f", caller), code(".text.t1", b"\xb8\x01\0\0\0\xc3")], [global("f", object.InSection(1)), global("t1", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], []])
  let second = unit("b.o", [null_section(), code(".text.g", caller), code(".text.t2", b"\xb8\x02\0\0\0\xc3")], [global("g", object.InSection(1)), global("t2", object.InSection(2))], [[], [reloc(0, 4, CALL, -4)], []])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.is_empty()
  assert kinds(folded, 0) == [0, 1, 1]
  assert kinds(folded, 1) == [0, 1, 1]
}

test references_to_different_undefined_symbols_do_not_fold {
  let body = b"\x90\x90\x90\x90\x90\x90"
  let first = unit("a.o", [null_section(), code(".text.f", body)], [global("f", object.InSection(1)), global("alpha", object.Undefined)], [[], [reloc(0, 3, CALL, -4)]])
  let second = unit("b.o", [null_section(), code(".text.g", body)], [global("g", object.InSection(1)), global("beta", object.Undefined)], [[], [reloc(0, 3, CALL, -4)]])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.is_empty()
}

test different_unwind_data_does_not_fold {
  let body = b"\x90\x90\x90\x90\x90\x90"
  let frames = bytes.concat([CIE, fde(28, 16, b"\0\x41\x0e\x10"), fde(48, 16, b"\0\x41\x0e\x18")])
  let eh = section(".eh_frame", abi.SHT_PROGBITS, abi.SHF_ALLOC, frames, 0)
  let object = unit("a.o", [null_section(), code(".text.f", body), code(".text.g", body), eh], [global("f", object.InSection(1)), global("g", object.InSection(2))], [[], [], [], [reloc(32, 1, 2, 0), reloc(52, 2, 2, 0)]])
  let folded = folded_for([object], asked(request.IcfAll))?
  assert folded.groups.is_empty()
  assert kinds(folded, 0) == [0, 1, 1, 1]
}

test equal_unwind_data_folds_and_drops_the_folded_fde {
  let body = b"\x90\x90\x90\x90\x90\x90"
  let frames = bytes.concat([CIE, fde(28, 16, b"\0\x41\x0e\x10"), fde(48, 16, b"\0\x41\x0e\x10")])
  let eh = section(".eh_frame", abi.SHT_PROGBITS, abi.SHF_ALLOC, frames, 0)
  let object = unit("a.o", [null_section(), code(".text.f", body), code(".text.g", body), eh], [global("f", object.InSection(1)), global("g", object.InSection(2))], [[], [], [], [reloc(32, 1, 2, 0), reloc(52, 2, 2, 0)]])
  let folded = folded_for([object], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.f)"
  assert folded.groups[0].members == ["a.o:(.text.g)"]
  assert kinds(folded, 0) == [0, 1, 0, 1]
  let dropped = folded.objects[0].relocations[3]
  assert dropped.symbols[0] == 1
  assert dropped.symbols[1] == 0
}

test safe_mode_keeps_address_taken_functions_and_folds_the_rest_into_them {
  let body = b"\xb8\x07\0\0\0\xc3"
  let holder = b"\x90\x90\x90\x90\x90\x90"
  let sections = [null_section(), code(".text.f", body), code(".text.g", body), code(".text.ptr", holder)]
  let globals = [global("f", object.InSection(1)), global("g", object.InSection(2)), global("ptr", object.InSection(3))]
  let relocations = [[], [], [], [reloc(0, 5, R_64, 0)]]
  let object = unit("a.o", sections, globals, relocations)
  let safe = folded_for([object], asked(request.IcfSafe))?
  assert safe.groups.len() == 1
  assert safe.groups[0].leader == "a.o:(.text.g)"
  assert safe.groups[0].members == ["a.o:(.text.f)"]
  let all = folded_for([object], asked(request.IcfAll))?
  assert all.groups.len() == 1
  assert all.groups[0].leader == "a.o:(.text.f)"
  assert all.groups[0].members == ["a.o:(.text.g)"]
}

test addrsig_limits_which_data_symbols_are_address_taken {
  let bytes = b"\x01\x02\x03\x04"
  let signature = section(".llvm_addrsig", SHT_LLVM_ADDRSIG, 0, b"\x05", 1)
  let object = unit("a.o", [null_section(), data(".rodata.x", bytes), data(".rodata.y", bytes), signature], [global("x", object.InSection(1)), global("y", object.InSection(2))], [[], [], [], []])
  let folded = folded_for([object], asked(request.IcfSafe))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.rodata.y)"
  assert folded.groups[0].members == ["a.o:(.rodata.x)"]
  let empty_signature = unit("b.o", [null_section(), data(".rodata.x", bytes), data(".rodata.y", bytes), section(".llvm_addrsig", SHT_LLVM_ADDRSIG, 0, b"", 1)], [global("x", object.InSection(1)), global("y", object.InSection(2))], [[], [], [], []])
  let packed = folded_for([empty_signature], asked(request.IcfSafe))?
  assert packed.groups.len() == 1
  assert packed.groups[0].leader == "b.o:(.rodata.x)"
  assert packed.groups[0].members == ["b.o:(.rodata.y)"]
}

test data_without_addrsig_is_address_taken_unless_ignored {
  let bytes = b"\x01\x02\x03\x04"
  let object = unit("a.o", [null_section(), data(".rodata.x", bytes), data(".rodata.y", bytes)], [global("x", object.InSection(1)), global("y", object.InSection(2))], [[], [], []])
  let safe = folded_for([object], asked(request.IcfSafe))?
  assert safe.groups.is_empty()
  let ignored = folded_for([object], {...asked(request.IcfAll), ignore_data_address_equality: true})?
  assert ignored.groups.len() == 1
  assert ignored.groups[0].leader == "a.o:(.rodata.x)"
  assert ignored.groups[0].members == ["a.o:(.rodata.y)"]
}

test exception_tables_are_compared_by_their_contents {
  let bytes = b"\x01\x02\x03\x04"
  let first = unit("a.o", [null_section(), section(".gcc_except_table.f", abi.SHT_PROGBITS, DATA, bytes, 0)], [global("f", object.InSection(1))], [[], []])
  let second = unit("b.o", [null_section(), section(".gcc_except_table.g", abi.SHT_PROGBITS, DATA, bytes, 0)], [global("g", object.InSection(1))], [[], []])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.gcc_except_table.f)"
  assert folded.groups[0].members == ["b.o:(.gcc_except_table.g)"]
  let other = unit("c.o", [null_section(), section(".gcc_except_table.h", abi.SHT_PROGBITS, DATA, b"\x05\x06\x07\x08", 0)], [global("h", object.InSection(1))], [[], []])
  let mixed = folded_for([first, other], asked(request.IcfAll))?
  assert mixed.groups.is_empty()
}

test the_entry_section_is_kept {
  let body = b"\xb8\x07\0\0\0\xc3"
  let first = unit("a.o", [null_section(), code(".text.main", body)], [global("_start", object.InSection(1))], [[], []])
  let second = unit("b.o", [null_section(), code(".text.other", body)], [global("other", object.InSection(1))], [[], []])
  let folded = folded_for([first, second], asked(request.IcfSafe))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.main)"
  assert folded.groups[0].members == ["b.o:(.text.other)"]
}

test safe_keeps_exported_functions_distinct_in_a_shared_object {
  let body = b"\xb8\x07\0\0\0\xc3"
  let object = unit("a.o", [null_section(), code(".text.foo", body), code(".text.bar", body)], [global("foo", object.InSection(1)), global("bar", object.InSection(2))], [[], [], []])
  let safe = folded_for([object], {...asked(request.IcfSafe), output_kind: request.Shared})?
  assert safe.groups.is_empty()
  let all = folded_for([object], {...asked(request.IcfAll), output_kind: request.Shared})?
  assert all.groups.len() == 1
}

test preemptible_calls_do_not_fold_with_local_calls_in_a_shared_object {
  let body = b"\xb8\x07\0\0\0\xc3"
  let caller = b"\x90\x90\x90\x90\x90\x90"
  let hidden = object.Symbol(name: "target_hidden", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 2, place: object.InSection(1))
  let visible = global("target_global", object.InSection(2))
  let object = unit("a.o", [null_section(), code(".text.target_hidden", body), code(".text.target_global", body), code(".text.caller_hidden", caller), code(".text.caller_global", caller)], [hidden, visible, global("caller_hidden", object.InSection(3)), global("caller_global", object.InSection(4))], [[], [], [], [reloc(0, 5, CALL, -4)], [reloc(0, 6, CALL, -4)]])
  let folded = folded_for([object], {...asked(request.IcfAll), output_kind: request.Shared})?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.target_hidden)"
  assert folded.groups[0].members == ["a.o:(.text.target_global)"]
}

pure strings(name: Str, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: DATA + abi.SHF_MERGE + abi.SHF_STRINGS, align: 8, entry_size: 1, size: data.len(), link: 0, info: 0, data: data)
}

test references_to_equal_string_literals_fold {
  let body = b"\xb8\x07\0\0\0\xc3"
  let first = unit("a.o", [null_section(), code(".text.f1", body), strings(".rodata.str1.8", b"a longer string\0foo\0")], [global("f1", object.InSection(1))], [[], [reloc(0, 2, R_64, 16)], []])
  let second = unit("b.o", [null_section(), code(".text.f2", body), strings(".rodata.str1.8", b"foo\0")], [global("f2", object.InSection(1))], [[], [reloc(0, 2, R_64, 0)], []])
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.f1)"
  assert folded.groups[0].members == ["b.o:(.text.f2)"]
  let other = unit("c.o", [null_section(), code(".text.f3", body), strings(".rodata.str1.8", b"bar\0")], [global("f3", object.InSection(1))], [[], [reloc(0, 2, R_64, 0)], []])
  let mixed = folded_for([first, other], asked(request.IcfAll))?
  assert mixed.groups.is_empty()
}

pure literal_unit(name: Str, body: Bytes, data: Bytes, offset: Int, addend: Int) -> object.Object {
  let sections = [null_section(), code(".text.f", body), strings(".rodata.str1.1", data)]
  let locals = [
    nothing(),
    object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InSection(1)),
    object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InSection(2)),
    object.Symbol(name: ".L.str", value: offset, size: 4, bind: abi.STB_LOCAL, kind: 1, visibility: 0, place: object.InSection(2)),
  ]
  object.Object(name: name,  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols(locals + [global("f_" + name, object.InSection(1))]),  first_global: 4,  relocations: object.columns_of_relocation_sections([[], [reloc(3, 3, 2, addend)], []]))
}

test object_symbols_in_string_literals_with_pc_relative_addends_fold {
  let body = b"\x48\x8d\x05\0\0\0\0\xc3"
  let first = literal_unit("a.o", body, b"a longer string\0foo\0", 16, -4)
  let second = literal_unit("b.o", body, b"foo\0", 0, -4)
  let folded = folded_for([first, second], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].saved == 8
  assert kinds(folded, 0) == [0, 1, 1]
  assert kinds(folded, 1) == [0, 0, 1]
  let other = literal_unit("c.o", body, b"bar\0", 0, -4)
  let mixed = folded_for([first, other], asked(request.IcfAll))?
  assert mixed.groups.is_empty()
  assert kinds(mixed, 1) == [0, 1, 1]
}

test group_display_normalizes_object_paths {
  let body = b"\xb8\x01\0\0\0\xc3"
  let first = unit("dir/../a.o", [null_section(), code(".text.f", body), code(".text.g", body)], [global("_start", object.InSection(1))], [[], [], []])
  let folded = folded_for([first], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.f)"
  assert folded.groups[0].members == ["a.o:(.text.g)"]
}

test refinement_splits_neighbors_over_multiple_rounds {
  let caller = b"\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90\x90"
  let callee = b"\x90\x90\x90\x90\x90\x90"
  let first = b"\xb8\x01\0\0\0\xc3"
  let second = b"\xb8\x02\0\0\0\xc3"
  let sections = [null_section(), code(".text.a1", caller), code(".text.a2", caller), code(".text.b1", callee), code(".text.b2", callee), code(".text.c1", first), code(".text.c2", second)]
  let globals = [global("a1", object.InSection(1)), global("a2", object.InSection(2)), global("b1", object.InSection(3)), global("b2", object.InSection(4)), global("c1", object.InSection(5)), global("c2", object.InSection(6))]
  let relocations = [[], [reloc(0, 9, CALL, -4), reloc(6, 10, CALL, -4)], [reloc(0, 9, CALL, -4), reloc(6, 10, CALL, -4)], [reloc(0, 11, CALL, -4)], [reloc(0, 12, CALL, -4)], [], []]
  let object = unit("a.o", sections, globals, relocations)
  let folded = folded_for([object], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "a.o:(.text.a1)"
  assert folded.groups[0].members == ["a.o:(.text.a2)"]
  assert kinds(folded, 0) == [0, 1, 0, 1, 1, 1, 1]
}

test same_content_with_different_flags_does_not_fold {
  let body = b"\x01\x02\x03\x04"
  let code_unit = unit("a.o", [null_section(), code(".text.f", body)], [global("f", object.InSection(1))], [[], []])
  let data_unit = unit("b.o", [null_section(), data(".rodata.g", body)], [global("g", object.InSection(1))], [[], []])
  let folded = folded_for([code_unit, data_unit], asked(request.IcfAll))?
  assert folded.groups.is_empty()
  assert kinds(folded, 0) == [0, 1]
  assert kinds(folded, 1) == [0, 1]
}

test unique_content_sections_between_duplicates_keep_the_first_leader {
  let body = b"\xb8\x01\0\0\0\xc3"
  let first = unit("a.o", [null_section(), code(".text.u", b"\xb8\x02\0\0\0\xc3")], [global("u", object.InSection(1))], [[], []])
  let second = unit("b.o", [null_section(), code(".text.f", body)], [global("f", object.InSection(1))], [[], []])
  let third = unit("c.o", [null_section(), code(".text.g", body)], [global("g", object.InSection(1))], [[], []])
  let fourth = unit("d.o", [null_section(), code(".text.v", b"\xb8\x03\0\0\0\xc3")], [global("v", object.InSection(1))], [[], []])
  let folded = folded_for([first, second, third, fourth], asked(request.IcfAll))?
  assert folded.groups.len() == 1
  assert folded.groups[0].leader == "b.o:(.text.f)"
  assert folded.groups[0].members == ["c.o:(.text.g)"]
  assert kinds(folded, 0) == [0, 1]
  assert kinds(folded, 1) == [0, 1]
  assert kinds(folded, 2) == [0, 0]
  assert kinds(folded, 3) == [0, 1]
}
