use src.cli.arguments
use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.image
use src.emit.sections
use src.emit.symbols
use src.layout.arrange
use src.layout.discard
use src.layout.merge
use src.resolve.symbols as resolve

const LIMITS = request.Limits()
const VISIBILITY_HIDDEN = 2

pure section(name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: entry_size, size: size, link: 0, info: 0, data: data)
}

pure zeros(size: Int) -> Bytes {
  bytes.zero(size) ?? b""
}

pure sym(name: Str, bind: Int, kind: Int, visibility: Int, place: object.Place, value: Int = 0, size: Int = 0) -> object.Symbol {
  object.Symbol(name: name, value: value, size: size, bind: bind, kind: kind, visibility: visibility, place: place)
}

pure nothing() -> object.Symbol {
  sym("", abi.STB_LOCAL, 0, 0, object.Undefined)
}

# Sections: 1 .text, 2 .data, 3 .rodata.str1.1, 4 a discarded .text.gone.
# Symbols: 1 a.c (FILE), 2 section, 3 .Llocal, 4 local_fn, 5 .Lstr in mergeable data,
# 6 dead_local, then globals 7 main, 8 hidden, 9 gone, 10 keep, 11 drop, 12 weak_missing.
pure fixture() -> plan.Resolution {
  let unit = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, 0, 16, zeros(16)),
      section(".data", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 16, zeros(16)),
      section(".rodata.str1.1", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 6, b".Lstr\0"),
      section(".text.gone", abi.SHT_NULL, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 0, 0, b""),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      sym("a.c", abi.STB_LOCAL, 4, 0, object.Absolute),
      sym("", abi.STB_LOCAL, abi.STT_SECTION, 0, object.InSection(1)),
      sym(".Llocal", abi.STB_LOCAL, 0, 0, object.InSection(1), 4),
      sym("local_fn", abi.STB_LOCAL, 2, 0, object.InSection(1)),
      sym(".Lstr", abi.STB_LOCAL, 0, 0, object.InSection(3)),
      sym("dead_local", abi.STB_LOCAL, 0, 0, object.InSection(4)),
      sym("main", abi.STB_GLOBAL, 2, 0, object.InSection(1), 0, 4),
      sym("hidden", abi.STB_GLOBAL, 1, VISIBILITY_HIDDEN, object.InSection(2), 0, 4),
      sym("gone", abi.STB_GLOBAL, 1, 0, object.InSection(4)),
      sym("keep", abi.STB_GLOBAL, 1, 0, object.InSection(2), 4, 4),
      sym("drop", abi.STB_GLOBAL, 1, 0, object.InSection(2), 8),
      sym("weak_missing", abi.STB_WEAK, 0, 0, object.Undefined),
    ]), 
    first_global: 7, 
    relocations: object.columns_of_relocation_sections([[], [], [], [], []]), 
  )
  plan.Resolution(objects: [unit], sites: {
    main: plan.Site(object: 0, symbol: 7),
    hidden: plan.Site(object: 0, symbol: 8),
    gone: plan.Site(object: 0, symbol: 9),
    keep: plan.Site(object: 0, symbol: 10),
    drop: plan.Site(object: 0, symbol: 11),
  })
}

pure layout_of() -> plan.Layout {
  plan.Layout(
    chunks: [
      plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, address: 4096, offset: 4096, size: 16, pieces: [plan.Piece(object: 0, section: 1, offset: 0)]),
      plan.Chunk(name: ".data", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 1, address: 8192, offset: 8192, size: 16, pieces: [plan.Piece(object: 0, section: 2, offset: 0)]),
      plan.Chunk(name: ".rodata.str1.1", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_MERGE + abi.SHF_STRINGS, align: 1, address: 12288, offset: 12288, size: 6, pieces: [plan.Piece(object: 0, section: 3, offset: 0)], entry_size: 1),
    ],
    segments: [],
    addresses: [[null, 4096, 8192, 12288, null]],
    file_size: 12294,
  )
}

pure word(table: Bytes, index: Int, at: Int, width: Int) -> Int {
  bytes.unpack_le(table, width: width, offset: index * 24 + at) ?? -1
}

pure name_at(strings: Bytes, offset: Int) -> Str {
  let end = strings.find(b"\0", start: offset) ?? offset
  strings[offset..end].utf8() ?? "?"
}

pure names_of(tables: sections.Tables) -> List[Str] {
  [name_at(tables.strtab, word(tables.symtab, index, 0, 4)) for index in range(tables.symtab.len() / 24)]
}

pure parsed(argv: List[Str]) -> request.Request {
  match arguments.parse(argv) {
    Ok(action) => {
      match action {
        arguments.Link(wanted, _) => wanted
        arguments.ShowVersion(_) => request.Request(inputs: [], limits: LIMITS)
        arguments.ShowHelp(_) => request.Request(inputs: [], limits: LIMITS)
      }
    }
    Err(problem) => {
      assert false, f"{argv.join(" ")}: {problem.message}"
      request.Request(inputs: [], limits: LIMITS)
    }
  }
}

test section_symbols_come_first_for_every_chunk_and_table {
  let tables = symbols.build(fixture(), layout_of())?
  assert tables.first_global == 10
  assert names_of(tables)[..7] == ["", "", "", "", "", "", ""]
  for index in range(6) {
    assert word(tables.symtab, 1 + index, 4, 1) == abi.STT_SECTION
    assert word(tables.symtab, 1 + index, 16, 8) == 0
  }
  assert word(tables.symtab, 1, 6, 2) == 1
  assert word(tables.symtab, 1, 8, 8) == 4096
  assert word(tables.symtab, 2, 6, 2) == 2
  assert word(tables.symtab, 2, 8, 8) == 8192
  assert word(tables.symtab, 3, 6, 2) == 3
  assert word(tables.symtab, 3, 8, 8) == 12288
  assert word(tables.symtab, 4, 6, 2) == 4
  assert word(tables.symtab, 5, 6, 2) == 5
  assert word(tables.symtab, 6, 6, 2) == 6
}

test default_symtab_keeps_file_and_normal_locals_and_drops_dot_L {
  let tables = symbols.build(fixture(), layout_of())?
  let names = names_of(tables)
  let kept = [names[index] for index in range(7, names.len())]
  assert kept == ["a.c", "local_fn", "hidden", "main", "keep", "drop", "weak_missing"], kept.join(",")
  assert word(tables.symtab, 7, 6, 2) == abi.SHN_ABS
  assert word(tables.symtab, 8, 8, 8) == 4096
  assert word(tables.symtab, 9, 4, 1) == abi.STB_LOCAL * 16 + 1
  assert word(tables.symtab, 9, 5, 1) == VISIBILITY_HIDDEN
  assert word(tables.symtab, 9, 8, 8) == 8192
  assert word(tables.symtab, 10, 5, 1) == 0
}

test plt_stub_symbols_are_written_undefined_with_the_import_name {
  let a = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b"")], 
    symbols: object.columns_of_symbols([nothing(), sym("puts", abi.STB_GLOBAL, abi.STT_FUNC, 0, object.Undefined)]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[]]), 
  )
  let linker = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".plt", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, 0, 24, zeros(24)),
    ], 
    symbols: object.columns_of_symbols([
      sym("puts$plt", abi.STB_LOCAL, abi.STT_FUNC, 0, object.InSection(1), 0),
      sym("puts", abi.STB_GLOBAL, abi.STT_FUNC, 0, object.InSection(1), 16),
    ]), 
    first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [a, linker], sites: { puts: plan.Site(object: 1, symbol: 1) })
  let layout = plan.Layout(
    chunks: [plan.Chunk(name: ".plt", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 16, address: 4096, offset: 4096, size: 24, pieces: [plan.Piece(object: 1, section: 1, offset: 0)])],
    segments: [], addresses: [[], [null, 4096]], file_size: 4120,
  )
  let rules = symbols.Rules(import_names: { puts: "puts@V1" })
  let tables = symbols.build(resolution, layout, false, rules)?
  let names = names_of(tables)
  assert names == ["", "", "", "", "", "puts$plt", "puts@V1"], names.join(",")
  assert tables.first_global == 6
  assert word(tables.symtab, 5, 4, 1) == abi.STB_LOCAL * 16 + abi.STT_FUNC
  assert word(tables.symtab, 5, 5, 1) == 0
  assert word(tables.symtab, 6, 4, 1) == abi.STB_GLOBAL * 16 + abi.STT_FUNC
  assert word(tables.symtab, 6, 5, 1) == 0
  assert word(tables.symtab, 6, 6, 2) == abi.SHN_UNDEF
  assert word(tables.symtab, 6, 8, 8) == 0
}

test linker_synthesized_symbols_have_default_visibility_in_the_symtab {
  let linker = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".dynamic", abi.SHT_DYNAMIC, abi.SHF_ALLOC + abi.SHF_WRITE, 8, 0, 16, zeros(16)),
    ], 
    symbols: object.columns_of_symbols([sym("_DYNAMIC", abi.STB_GLOBAL, 0, VISIBILITY_HIDDEN, object.InSection(1), 0)]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [linker], sites: { _DYNAMIC: plan.Site(object: 0, symbol: 0) })
  let layout = plan.Layout(
    chunks: [plan.Chunk(name: ".dynamic", kind: abi.SHT_DYNAMIC, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 8, address: 4096, offset: 4096, size: 16, pieces: [plan.Piece(object: 0, section: 1, offset: 0)])],
    segments: [], addresses: [[null, 4096]], file_size: 4112,
  )
  let tables = symbols.build(resolution, layout)?
  let names = names_of(tables)
  assert names[5] == "_DYNAMIC", names.join(",")
  assert word(tables.symtab, 5, 4, 1) == abi.STB_LOCAL * 16 + 0
  assert word(tables.symtab, 5, 5, 1) == 0
}

test discard_none_keeps_dot_L_but_not_in_a_mergeable_section {
  let rules = symbols.Rules(discard_locals: false)
  let tables = symbols.build(fixture(), layout_of(), false, rules)?
  let names = names_of(tables)
  let kept = [names[index] for index in range(7, names.len())]
  assert kept == ["a.c", ".Llocal", "local_fn", "hidden", "main", "keep", "drop", "weak_missing"], kept.join(",")
}

test discard_all_drops_input_locals_and_keeps_sections_globals_and_hidden {
  let rules = symbols.Rules(discard_all: true)
  let tables = symbols.build(fixture(), layout_of(), false, rules)?
  let names = names_of(tables)
  assert names.len() == 12
  assert [names[index] for index in range(7, names.len())] == ["hidden", "main", "keep", "drop", "weak_missing"]
  assert tables.first_global == 8
  assert word(tables.symtab, 1, 4, 1) == abi.STT_SECTION
}

test retain_symbols_file_keeps_named_globals_and_section_symbols_only {
  let rules = symbols.Rules(retained: ["hidden", "keep", "gone", "weak_missing", "local_fn"])
  let tables = symbols.build(fixture(), layout_of(), false, rules)?
  let names = names_of(tables)
  assert names.len() == 10
  assert [names[index] for index in range(7, names.len())] == ["hidden", "keep", "weak_missing"]
  assert tables.first_global == 8
  assert word(tables.symtab, 7, 4, 1) == abi.STB_LOCAL * 16 + 1
  assert word(tables.symtab, 8, 4, 1) == abi.STB_GLOBAL * 16 + 1
  assert word(tables.symtab, 8, 8, 8) == 8196
  assert word(tables.symtab, 9, 4, 1) == abi.STB_WEAK * 16
}

test retained_names_trim_spaces_and_tabs_and_skip_empty_lines {
  assert symbols.retained_names(b" foo \n\tbar\t\n\n  baz\n") == ["foo", "bar", "baz"]
  assert symbols.retained_names(b"") == []
  assert symbols.retained_names(b"only") == ["only"]
}

test strip_debug_removes_debug_sections_and_their_symbols_but_keeps_symtab {
  let unit = object.Object(
    name: "d.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 0, 4, zeros(4)),
      section(".debug_info", abi.SHT_PROGBITS, 0, 1, 0, 8, b"\x01\x02"),
      section(".debug_str", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 4, b"ab\0"),
    ], 
    symbols: object.columns_of_symbols([
      nothing(),
      sym("local_dbg", abi.STB_LOCAL, 0, 0, object.InSection(2)),
      sym("main", abi.STB_GLOBAL, 2, 0, object.InSection(1)),
    ]), 
    first_global: 2, 
    relocations: object.columns_of_relocation_sections([[], [], [], []]), 
  )
  let stripped = discard.strip_debug([unit])
  let resolution = resolve.resolve(stripped)?
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  let tables = symbols.build(resolution, layout)?
  assert [chunk.name for chunk in layout.chunks] == [".text"]
  let names = names_of(tables)
  assert "main" in names
  assert "local_dbg" not in names
  assert tables.first_global == 5
}

test symbols_in_sections_that_are_not_loaded_keep_their_offset_in_the_section {
  let unit = object.Object(
    name: "d.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), section(".debug_info", abi.SHT_PROGBITS, 0, 1, 0, 16, zeros(16))], 
    symbols: object.columns_of_symbols([nothing(), sym("dbg_local", abi.STB_LOCAL, 0, 0, object.InSection(1), 4)]), 
    first_global: 2,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [unit], sites: {})
  let layout = plan.Layout(
    chunks: [plan.Chunk(name: ".debug_info", kind: abi.SHT_PROGBITS, flags: 0, align: 1, address: 0, offset: 100, size: 16, pieces: [plan.Piece(object: 0, section: 1, offset: 0)])],
    segments: [], addresses: [[null, null]], positions: [[null, 0]], file_size: 116,
  )
  let tables = symbols.build(resolution, layout)?
  let names = names_of(tables)
  assert names.len() == 6, f"{tables.first_global} {names.join(",")}"
  assert names[5] == "dbg_local"
  assert word(tables.symtab, 5, 6, 2) == 1
  assert word(tables.symtab, 5, 8, 8) == 4
}

test ordinary_output_sections_drop_merge_flags_but_linker_merged_ones_keep_them {
  let unit = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".rodata.str1.1", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 4, b"abcd"),
    ], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [unit], sites: {})
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  assert layout.chunks.len() == 1
  assert layout.chunks[0].name == ".rodata"
  assert layout.chunks[0].flags.word_and(abi.SHF_MERGE + abi.SHF_STRINGS) == 0
  assert layout.chunks[0].entry_size == 0
}

test non_allocated_mergeable_sections_merge_too {
  let a = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), section(".debug_str", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 4, b"a\0b\0")], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let b = object.Object(
    name: "b.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), section(".debug_str", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 4, b"b\0c\0")], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let merged = merge.merge([a, b])?
  assert merged.part.sections.len() == 1
  assert merged.part.sections[0].name == ".debug_str"
  assert merged.part.sections[0].data == b"c\0b\0a\0"
}

test comment_merges_strings_dedups_and_adds_the_donor_text {
  let a = object.Object(
    name: "a.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), section(".comment", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 9, b"same\0one\0")], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let b = object.Object(
    name: "b.o",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), section(".comment", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 9, b"same\0two\0")], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let merged = merge.merge([a, b], "mold test version")?
  assert merged.part.sections.len() == 1
  let comment = merged.part.sections[0]
  assert comment.name == ".comment"
  assert comment.kind == abi.SHT_PROGBITS
  assert comment.flags == abi.SHF_MERGE + abi.SHF_STRINGS
  assert comment.entry_size == 1
  assert comment.align == 1
  assert comment.data == b"two\0mold test version\0one\0same\0"
  for unit in merged.objects {
    assert unit.sections[1].kind == abi.SHT_NULL
    assert unit.sections[1].size == 0
    assert unit.sections[1].data == b""
  }
  let plain = merge.merge([a, b])?
  assert plain.part.sections[0].data == b"two\0one\0same\0"
}

test merged_comment_section_keeps_merge_and_strings_flags {
  let comment = section(".comment", abi.SHT_PROGBITS, abi.SHF_MERGE + abi.SHF_STRINGS, 1, 1, 8, b"abc\0def\0")
  let unit = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, 0, b""), comment], 
    symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let resolution = plan.Resolution(objects: [unit], sites: {})
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  assert layout.chunks.len() == 1
  assert layout.chunks[0].name == ".comment"
  assert layout.chunks[0].flags.word_and(abi.SHF_MERGE + abi.SHF_STRINGS) == abi.SHF_MERGE + abi.SHF_STRINGS
  assert layout.chunks[0].entry_size == 1
}

test zero_to_bss_converts_only_eligible_zero_sections {
  let unit = object.Object(
    name: "z.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".zero", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, zeros(8)),
      section(".const", abi.SHT_PROGBITS, abi.SHF_ALLOC, 1, 0, 8, zeros(8)),
      section(".codez", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_EXECINSTR, 1, 0, 8, zeros(8)),
      section(".relz", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, zeros(8)),
      section(".mix", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, b"\0\0\0\0\0\0\0\x01"),
      section(".empty", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 0, b""),
      section(".bss", abi.SHT_NOBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, b""),
      section(".gone", abi.SHT_NULL, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, zeros(8)),
    ], 
    symbols: object.columns_of_symbols([nothing(), sym("z_sym", abi.STB_GLOBAL, 1, 0, object.InSection(1), 4)]), 
    first_global: 1, 
    relocations: object.columns_of_relocation_sections([[], [], [], [], [object.Relocation(offset: 0, kind: 1, symbol: 0, addend: 0)], [], [], [], []]), 
  )
  let converted = discard.zero_to_bss([unit])
  let result = converted[0]
  assert result.sections[1].kind == abi.SHT_NOBITS
  assert result.sections[1].size == 8
  assert result.sections[1].data == b""
  assert result.sections[1].flags == abi.SHF_ALLOC + abi.SHF_WRITE
  assert result.sections[2].kind == abi.SHT_PROGBITS
  assert result.sections[3].kind == abi.SHT_PROGBITS
  assert result.sections[4].kind == abi.SHT_PROGBITS
  assert result.sections[5].kind == abi.SHT_PROGBITS
  assert result.sections[6].kind == abi.SHT_PROGBITS
  assert result.sections[7].kind == abi.SHT_NOBITS
  assert result.sections[8].kind == abi.SHT_NULL
  assert result.symbols == unit.symbols
  let layout_unit = object.Object(
    name: "l.o",  machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, 0, b""),
      section(".zero", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 0, 8, zeros(8)),
      section(".const", abi.SHT_PROGBITS, abi.SHF_ALLOC, 1, 0, 8, zeros(8)),
    ], 
    symbols: object.columns_of_symbols([nothing()]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let laid = discard.zero_to_bss([layout_unit])
  let resolution = plan.Resolution(objects: laid, sites: {})
  let layout = arrange.arrange(resolution, request.Amd64, LIMITS)?
  let zero = [chunk for chunk in layout.chunks if chunk.name == ".zero"]
  let constant = [chunk for chunk in layout.chunks if chunk.name == ".const"]
  assert zero.len() == 1 and zero[0].kind == abi.SHT_NOBITS
  assert zero[0].size == 8
  assert constant.len() == 1 and constant[0].kind == abi.SHT_PROGBITS
}

test without_section_headers_the_tail_writes_tables_but_no_headers {
  let rules = symbols.Rules(headers: false)
  let tables = symbols.build(fixture(), layout_of(), false, rules)?
  assert tables.first_global == 9
  let tail = sections.tail(layout_of(), tables, 12300, false)?
  assert tail.count == 0
  assert tail.names_index == 0
  assert tail.table_offset == 0
  assert tail.header_size == 0
  assert tail.data.starts_with(tables.strtab)
  assert tail.data.len() == tables.strtab.len() + (8 - (12300 + tables.strtab.len()) % 8) % 8 + tables.symtab.len()
  assert tail.data[tail.data.len() - tables.symtab.len()..] == tables.symtab
  let empty = sections.tail(layout_of(), null, 12300, false)?
  assert empty.data == b""
  assert empty.count == 0
  assert empty.header_size == 0
}

test image_without_section_headers_zeroes_the_header_and_keeps_tables {
  let layout = layout_of()
  let rules = symbols.Rules(headers: false)
  let plain = image.image(fixture(), layout, request.Amd64, 4096, false, rules: rules)?
  let stripped = image.image(fixture(), layout, request.Amd64, 4096, true, rules: rules)?
  for image in [plain, stripped] {
    assert (bytes.unpack_le(image, width: 8, offset: 40) ?? -1) == 0
    assert (bytes.unpack_le(image, width: 2, offset: 58) ?? -1) == 0
    assert (bytes.unpack_le(image, width: 2, offset: 60) ?? -1) == 0
    assert (bytes.unpack_le(image, width: 2, offset: 62) ?? -1) == 0
  }
  assert plain.len() > stripped.len()
  let headed = image.image(fixture(), layout, request.Amd64, 4096, false)?
  assert (bytes.unpack_le(headed, width: 8, offset: 40) ?? 0) != 0
  assert (bytes.unpack_le(headed, width: 2, offset: 58) ?? 0) == 64
  assert (bytes.unpack_le(headed, width: 2, offset: 60) ?? 0) == 7
}

test command_line_normalizes_options_as_the_donor_does {
  let retained = parsed(["--strip-all", "--discard-all", "--retain-symbols-file=names"])
  assert retained.strip == request.KeepAll
  assert retained.discard_all == false
  assert retained.retain_symbols_file == "names"
  assert parsed(["-S"]).strip == request.StripDebug
  assert parsed(["--strip-all", "--strip-debug"]).strip == request.StripAll
  assert parsed(["--strip-debug", "--strip-all"]).strip == request.StripAll
  let relocatable = parsed(["-r", "-x", "-X", "-s"])
  assert relocatable.output_kind == request.Relocatable
  assert relocatable.discard_all == false
  assert relocatable.discard_locals == false
  assert relocatable.strip == request.StripDebug
  let none = parsed(["--discard-none"])
  assert none.discard_all == false and none.discard_locals == false
  assert parsed(["--discard-locals"]).discard_locals == true
  assert parsed(["--zero-to-bss"]).zero_to_bss == true
  assert parsed(["-z", "nosectionheader"]).z_sectionheader == false
  assert parsed(["-x"]).discard_all == true
  assert parsed(["-X"]).discard_locals == true
  assert parsed(["--discard-all"]).discard_all == true
  assert parsed(["-s", "-S", "--retain-symbols-file=n"]).strip == request.StripDebug
  assert parsed(["-S", "--retain-symbols-file=n"]).strip == request.StripDebug
}
