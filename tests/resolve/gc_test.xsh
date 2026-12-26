use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.resolve.gc
use src.resolve.symbols

const CODE = 6
const DATA = 3
const R_64 = 1

pure section(name: Str, kind: Int, flags: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size)? }
  object.Section(name: name, kind: kind, flags: flags, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure code(name: Str) -> object.Section {
  section(name, abi.SHT_PROGBITS, CODE, 16)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure nothing() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

# Symbol i for i >= 1 is the section symbol of section i. Globals follow.
pure section_symbols(count: Int) -> List[object.Symbol] {
  [nothing()] + [object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InSection(index)) for index in range(1, count)]
}

pure global(name: Str, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: place)
}

pure reloc(offset: Int, symbol: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: R_64, symbol: symbol, addend: 0)
}

pure unit(name: Str, sections: List[object.Section], globals: List[object.Symbol], relocations: List[List[object.Relocation]]) -> object.Object {
  let locals = section_symbols(sections.len())
  object.Object(name: name,  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols(locals + globals),  first_global: locals.len(),  relocations: object.columns_of_relocation_sections(relocations))
}

pure asked(entry: Str) -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), entry: entry, gc_sections: true)
}

proc collect(objects: List[object.Object], entry: Str) -> Result[gc.Collected, failure.LinkError] {
  gc.collect(symbols.resolve(objects)?, asked(entry))
}

pure kinds(result: gc.Collected, object_index: Int) -> List[Int] {
  [section.kind for section in result.objects[object_index].sections]
}

test unreachable_sections_are_discarded_and_what_they_refer_to_with_them {
  # 1 main -> 2 used; 3 dead -> 4 only_dead; 5 empty.
  let sections = [null_section(), code(".text.main"), code(".text.used"), code(".text.dead"), section(".data.only_dead", abi.SHT_PROGBITS, DATA, 8), section(".bss", abi.SHT_NOBITS, DATA, 8)]
  let unit = unit("a.o", sections, [global("_start", object.InSection(1))], [[], [reloc(0, 2)], [], [reloc(0, 4)], [], []])
  let result = collect([unit], "_start")?
  assert kinds(result, 0) == [0, 1, 1, 0, 0, 0]
  assert result.removed == ["a.o:(.text.dead)", "a.o:(.data.only_dead)", "a.o:(.bss)"]
  assert object.relocation_count(result.objects[0].relocations[3]) == 0
  assert result.objects[0].sections[3].size == 0
  assert result.objects[0].sections[3].data == b""
  assert result.objects[0].relocations[1] == unit.relocations[1]
}

test a_global_reference_reaches_the_definition_in_another_object {
  let first = unit("a.o", [null_section(), code(".text.main")], [global("_start", object.InSection(1)), global("helper", object.Undefined)], [[], [reloc(0, 3)]])
  let second = unit("b.o", [null_section(), code(".text.helper"), code(".text.unused")], [global("helper", object.InSection(1))], [[], [], []])
  let result = collect([first, second], "_start")?
  assert kinds(result, 1) == [0, 1, 0]
  assert result.removed == ["b.o:(.text.unused)"]
}

test a_dead_section_may_refer_to_a_symbol_nothing_defines {
  let unit = unit("a.o", [null_section(), code(".text.main"), code(".text.dead")], [global("_start", object.InSection(1)), global("nowhere", object.Undefined)], [[], [], [reloc(0, 3)]])
  let result = collect([unit], "_start")?
  assert kinds(result, 0) == [0, 1, 0]
}

test the_entry_and_the_undefined_symbols_are_roots {
  let sections = [null_section(), code(".text.entry"), code(".text.forced"), code(".text.dead")]
  let unit = unit("a.o", sections, [global("start", object.InSection(1)), global("forced", object.InSection(2))], [[], [], [], []])
  let wanted = {...asked("start"), undefined: ["forced"]}
  let result = gc.collect(symbols.resolve([unit])?, wanted)?
  assert kinds(result, 0) == [0, 1, 1, 0]
  let missing = collect([unit], "no_such_entry")?
  assert kinds(missing, 0) == [0, 0, 0, 0]
}

test retained_runtime_and_unloaded_sections_are_never_discarded {
  let sections = [
    null_section(),
    section(".kept", abi.SHT_PROGBITS, 2 + abi.SHF_GNU_RETAIN, 8),
    section(".note.x", abi.SHT_NOTE, 2, 8),
    section(".init_array.5", abi.SHT_INIT_ARRAY, 3, 8),
    section(".ctors.7", abi.SHT_PROGBITS, 3, 8),
    section(".fini", abi.SHT_PROGBITS, CODE, 8),
    section(".text.dead", abi.SHT_PROGBITS, CODE, 8),
    section(".debug_info", abi.SHT_PROGBITS, 0, 8),
    section(".initial", abi.SHT_PROGBITS, DATA, 8),
  ]
  let unit = unit("a.o", sections, [], [[] for _ in sections])
  let result = collect([unit], "_start")?
  assert kinds(result, 0)[1..8] == [1, 7, 14, 1, 1, 0, 1]
  assert result.removed == ["a.o:(.text.dead)"]
}

test a_start_or_stop_reference_keeps_every_section_of_that_name {
  let sections = [null_section(), code(".text.main"), section("items", abi.SHT_PROGBITS, DATA, 4), section("items", abi.SHT_PROGBITS, DATA, 4), section("other", abi.SHT_PROGBITS, DATA, 4), section(".not.c", abi.SHT_PROGBITS, DATA, 4)]
  let first = unit("a.o", sections, [global("_start", object.InSection(1)), global("__start_items", object.Undefined)], [[], [reloc(0, 7)], [], [], [], []])
  let second = unit("b.o", [null_section(), section("items", abi.SHT_PROGBITS, DATA, 4)], [], [[], []])
  let result = collect([first, second], "_start")?
  assert kinds(result, 0) == [0, 1, 1, 1, 0, 0]
  assert kinds(result, 1) == [0, 1]
}

test a_start_symbol_that_an_input_defines_keeps_nothing_by_name {
  let sections = [null_section(), code(".text.main"), section("items", abi.SHT_PROGBITS, DATA, 4)]
  let unit = unit("a.o", sections, [global("_start", object.InSection(1)), global("__start_items", object.InSection(1))], [[], [reloc(0, 4)], []])
  let result = collect([unit], "_start")?
  assert kinds(result, 0) == [0, 1, 0]
}

# A CIE (offset 0, 12 bytes), an FDE (offset 12, 24 bytes) and the zero terminator.
pure frame_data() -> Bytes {
  bytes.concat([b"\x08\0\0\0\0\0\0\0\0\0\0\0", b"\x14\0\0\0\x14\0\0\0", bytes.zero(16)?, b"\0\0\0\0"])
}

pure frame_unit(relocations: List[object.Relocation], data: Bytes) -> object.Object {
  # 1 main, 2 personality, 3 dead function, 4 except table of main, 5 except table of dead, 6 .eh_frame
  let frame = object.Section(name: ".eh_frame", kind: abi.SHT_PROGBITS, flags: 2, align: 8, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
  let sections = [null_section(), code(".text.main"), code(".text.personality"), code(".text.dead"), section(".gcc_except_table.main", abi.SHT_PROGBITS, 2, 8), section(".gcc_except_table.dead", abi.SHT_PROGBITS, 2, 8), frame]
  unit("a.o", sections, [global("_start", object.InSection(1))], [[], [], [], [], [], [], relocations])
}

test eh_frame_is_kept_and_its_cies_and_live_functions_keep_their_tables {
  # The CIE names the personality, the FDE names main and its table.
  let live = frame_unit([reloc(9, 2), reloc(20, 1), reloc(28, 4)], frame_data())
  let result = collect([live], "_start")?
  assert kinds(result, 0) == [0, 1, 1, 0, 1, 0, 1]
  assert result.removed == ["a.o:(.text.dead)", "a.o:(.gcc_except_table.dead)"]
}

test eh_frame_does_not_keep_the_functions_it_describes {
  let dead = frame_unit([reloc(9, 2), reloc(20, 3), reloc(28, 5)], frame_data())
  let result = collect([dead], "_start")?
  assert kinds(result, 0) == [0, 1, 1, 0, 0, 0, 1]
  assert result.objects[0].relocations[6] == dead.relocations[6]
}

test a_broken_eh_frame_is_malformed {
  let result = collect([frame_unit([], b"\x40\0\0\0\0\0\0\0")], "_start")
  assert match result {
    Err(failure.LinkError.Malformed {..}) => true
    else => false
  }
}

test only_names_referenced_by_live_sections_are_marked {
  let sections = [null_section(), code(".text.main"), code(".text.dead")]
  let unit = unit("a.o", sections, [
    global("_start", object.InSection(1)),
    global("live", object.Undefined),
    global("dead", object.Undefined),
  ], [[], [reloc(0, 4)], [reloc(0, 5)]])
  let result = collect([unit], "_start")?
  assert kinds(result, 0) == [0, 1, 0]
  assert "live" in result.marked
  assert "dead" not in result.marked
}

test a_patchable_table_stays_while_its_code_is_live_and_never_keeps_it_by_name {
  let table_live = object.Section(name: "__patchable_function_entries", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + 128, align: 8, entry_size: 0, size: 8, link: 1, info: 0, data: bytes.zero(8)?)
  let table_dead = object.Section(name: "__patchable_function_entries", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + 128, align: 8, entry_size: 0, size: 8, link: 3, info: 0, data: bytes.zero(8)?)
  let sections = [null_section(), code(".text.live"), table_live, code(".text.dead"), table_dead]
  let unit = unit("a.o", sections, [
    global("_start", object.InSection(1)),
    global("__start___patchable_function_entries", object.Undefined),
  ], [[], [reloc(8, 6)], [], [], []])
  let result = collect([unit], "_start")?
  assert kinds(result, 0) == [0, 1, 1, 0, 0]
  assert result.removed == ["a.o:(.text.dead)", "a.o:(__patchable_function_entries)"]
}

test exported_symbols_are_roots_for_a_shared_output_and_gc_keep_exported {
  let sections = [null_section(), code(".text.exported"), code(".text.hidden")]
  let visible = global("exported", object.InSection(1))
  let hidden = {...global("hidden", object.InSection(2)), visibility: 2}
  let unit = unit("a.o", sections, [visible, hidden], [[], [], []])
  let shared = collect([unit], "_start")?
  assert kinds(shared, 0) == [0, 0, 0]
  let shared_wanted = {...asked("_start"), output_kind: request.Shared}
  let shared_result = gc.collect(symbols.resolve([unit])?, shared_wanted)?
  assert kinds(shared_result, 0) == [0, 1, 0]
  let kept_wanted = {...asked("_start"), gc_keep_exported: true}
  let kept_result = gc.collect(symbols.resolve([unit])?, kept_wanted)?
  assert kinds(kept_result, 0) == [0, 1, 0]
}

test removed_lines_normalize_the_file_path {
  let sections = [null_section(), code(".text.main"), code(".text.dead")]
  let obj = unit("dir/../a.o", sections, [global("_start", object.InSection(1))], [[], [], []])
  let result = collect([obj], "_start")?
  assert result.removed == ["a.o:(.text.dead)"]
}
