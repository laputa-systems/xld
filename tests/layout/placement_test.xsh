use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.layout.placement
use src.layout.segments
use src.linker.boundaries
use src.resolve.symbols

const LIMITS = request.Limits()

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size) ?? b"" }
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure holder(sections: List[object.Section]) -> object.Object {
  object.Object(name: "t.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0, 1, 0)] + sections,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[] for _ in range(sections.len() + 1)]))
}

pure laid_out(unit: object.Object, settings: placement.Settings, machine: request.Machine = request.Amd64) -> Result[plan.Layout, failure.LinkError] {
  arrange.arrange(plan.Resolution(objects: [unit], sites: {}), machine, LIMITS, request.Static, false, segments.Options(), settings)
}

pure chunk_named(layout: plan.Layout, name: Str) -> plan.Chunk {
  for chunk in layout.chunks {
    if chunk.name == name { return chunk }
  }
  assert false, f"no chunk {name}"
  plan.Chunk(name: name, kind: 0, flags: 0, align: 1, address: 0, offset: 0, size: 0, pieces: [])
}

pure failure_text(result: Result[plan.Layout, failure.LinkError]) -> Str {
  match result {
    Ok(_) => ""
    Err(error) => error.message
  }
}

test unique_keeps_matching_sections_from_merging {
  let unit = holder([
    section(".data.foo.1", abi.SHT_PROGBITS, 3, 1, 2),
    section(".data.foo.2", abi.SHT_PROGBITS, 3, 1, 1),
    section(".data.bar.1", abi.SHT_PROGBITS, 3, 1, 2),
  ])
  let default = laid_out(unit, placement.Settings())?
  assert [chunk.name for chunk in default.chunks] == [".data"]
  let kept = laid_out(unit, placement.Settings(unique_globs: ["*foo*"]))?
  let names = [chunk.name for chunk in kept.chunks]
  assert ".data.foo.1" in names and ".data.foo.2" in names and ".data" in names, names.join(",")
}

test invalid_unique_pattern_names_the_option {
  let prepared = placement.prepare(placement.Settings(unique_globs: ["*foo["]))
  match prepared {
    Ok(_) => assert false, "the invalid pattern compiled"
    Err(error) => assert error.message == "-unique: invalid glob pattern: *foo[", error.message
  }
}

test discard_section_drops_matching_input_sections {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 4),
    section(".foo", abi.SHT_PROGBITS, 3, 1, 8),
    section(".bar", abi.SHT_PROGBITS, 3, 1, 8),
  ])
  let layout = laid_out(unit, placement.Settings(discard_sections: [".foo"]))?
  let names = [chunk.name for chunk in layout.chunks]
  assert ".foo" not in names and ".bar" in names, names.join(",")
}

test keep_text_section_prefix_keeps_hot_unknown_and_unlikely_separate {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.hot", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.hot.foo", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.unknown.bar", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.unlikely.baz", abi.SHT_PROGBITS, 6, 1, 1),
  ])
  let plain = laid_out(unit, placement.Settings())?
  assert [chunk.name for chunk in plain.chunks] == [".text"]
  let kept = laid_out(unit, placement.Settings(keep_text_section_prefix: true))?
  let names = [chunk.name for chunk in kept.chunks]
  assert names == [".text.hot", ".text.unknown", ".text.unlikely", ".text"] or names == [".text", ".text.hot", ".text.unknown", ".text.unlikely"], names.join(",")
  assert chunk_named(kept, ".text.hot").size == 2
  assert chunk_named(kept, ".text.unknown").size == 1
  assert chunk_named(kept, ".text.unlikely").size == 1
  let small = laid_out(holder([section(".srodata", abi.SHT_PROGBITS, 2, 1, 1), section(".srodata.foo", abi.SHT_PROGBITS, 2, 1, 1)]), placement.Settings())?
  assert [chunk.name for chunk in small.chunks] == [".srodata"]
}

test linker_merged_sections_keep_their_names {
  let unit = object.Object(
    name: "<linker>",  machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0),
      section(".rodata.str1.1", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_MERGE + abi.SHF_STRINGS, 1, 4),
    ], 
    symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert names == [".rodata.str1.1"], names.join(",")
}

test output_sections_merge_across_input_flags {
  let unit = holder([
    section(".foobar", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 1, 4),
    section(".foobar", abi.SHT_PROGBITS, abi.SHF_ALLOC, 1, 4),
    section(".foobar", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 4),
  ])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert names == [".foobar"], names.join(",")
  assert chunk_named(layout, ".foobar").flags.word_and(7) == 7
  assert chunk_named(layout, ".foobar").size == 12
}

test extended_section_numbering_tables_are_not_output_sections {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 4),
    section(".symtab_shndx", abi.SHT_SYMTAB_SHNDX, 0, 4, 16),
  ])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert names == [".text"], names.join(",")
}

test an_unknown_section_type_is_refused_with_the_donor_wording {
  let unit = holder([section(".my_section", 2147483648, abi.SHF_ALLOC, 1, 4)])
  let message = failure_text(laid_out(unit, placement.Settings()))
  assert message == "unsupported: t.o: .my_section: unsupported section type: 0x80000000", message
}

test a_non_alloc_section_in_the_os_specific_range_is_admitted_like_the_donor {
  # SHT_LLVM_DEPENDENT_LIBRARIES (.deplibs), non-ALLOC, OS-specific range without SHF_OS_NONCONFORMING.
  let unit = holder([section(".deplibs", 1879002116, 0, 1, 12), section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert ".deplibs" in names, names.join(",")
  assert chunk_named(layout, ".deplibs").kind == 1879002116
}

test a_non_alloc_section_in_the_user_range_is_admitted_like_the_donor {
  let unit = holder([section(".my_user", 2147483648, 0, 1, 8), section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert ".my_user" in names, names.join(",")
}

test a_non_alloc_os_specific_section_marked_nonconforming_is_refused {
  let unit = holder([section(".my_os", 1879002116, 256, 1, 4), section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let message = failure_text(laid_out(unit, placement.Settings()))
  assert message == "unsupported: t.o: section .my_os of type 1879002116 that is not loaded", message
}

test text_startup_and_exit_are_their_own_output_sections {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.startup", abi.SHT_PROGBITS, 6, 1, 2),
    section(".text.startup.foo", abi.SHT_PROGBITS, 6, 1, 3),
    section(".text.exit", abi.SHT_PROGBITS, 6, 1, 4),
    section(".text.exit.bar", abi.SHT_PROGBITS, 6, 1, 5),
  ])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert names == [".text.startup", ".text.exit", ".text"], names.join(",")
  assert chunk_named(layout, ".text.startup").size == 5
  assert chunk_named(layout, ".text.exit").size == 9
}

test section_align_sets_alignment_and_address_above_page_size {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 4),
    section(".foo", abi.SHT_PROGBITS, 3, 1, 8),
  ])
  var alignments: Map[Int] = {}
  alignments[".foo"] = 8192
  let layout = laid_out(unit, placement.Settings(section_align: alignments))?
  let foo = chunk_named(layout, ".foo")
  assert foo.align == 8192
  assert foo.address % 8192 == 0
  assert foo.address >= 8192
}

test base_address_options_and_alignment_check {
  let unit = holder([section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let named = laid_out(unit, placement.Settings(image_base: 8388608))?
  let named_load = (named.segments |> where .kind == abi.PT_LOAD)[0]
  assert named_load.address == 8388608
  assert chunk_named(named, ".text").address >= 8388608
  let segment = laid_out(unit, placement.Settings(ttext_segment: 150995457))?
  let shifted_load = (segment.segments |> where .kind == abi.PT_LOAD)[0]
  assert shifted_load.address == 150994944
  let pie = arrange.arrange(plan.Resolution(objects: [unit], sites: {}), request.Arm64, LIMITS, request.Pie, false, segments.Options(), placement.Settings(image_base: 8388608))?
  let first_load = [segment for segment in pie.segments if segment.kind == abi.PT_LOAD][0]
  assert first_load.address == 0
  let bad = failure_text(laid_out(unit, placement.Settings(image_base: 4097)))
  assert bad == "-image-base must be a multiple of -max-page-size", bad
}

test reverse_sections_reverses_members_and_keeps_their_offsets {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text.a", abi.SHT_PROGBITS, 6, 4, 4),
    section(".text.b", abi.SHT_PROGBITS, 6, 4, 8),
    section(".text.c", abi.SHT_PROGBITS, 6, 4, 12),
  ])
  let layout = laid_out(unit, placement.Settings(shuffle: request.Reversed))?
  let text = chunk_named(layout, ".text")
  let sections = [unit.sections[piece.section].name for piece in text.pieces]
  assert sections == [".text.c", ".text.b", ".text.a", ".text"], sections.join(",")
  assert [piece.offset for piece in text.pieces] == [0, 12, 20, 24]
  assert text.size == 25
}

test seeded_shuffle_is_deterministic_and_seed_changes_order {
  var sections = [section(".text", abi.SHT_PROGBITS, 6, 1, 1)]
  for index in range(24) { sections += [section(f".text.fn{index}", abi.SHT_PROGBITS, 6, 1, 4 + index)] }
  let unit = holder(sections)
  let first = laid_out(unit, placement.Settings(shuffle: request.ShuffledSeed(42)))?
  let second = laid_out(unit, placement.Settings(shuffle: request.ShuffledSeed(42)))?
  let other = laid_out(unit, placement.Settings(shuffle: request.ShuffledSeed(5)))?
  assert first == second
  let first_order = [piece.section for piece in chunk_named(first, ".text").pieces]
  let other_order = [piece.section for piece in chunk_named(other, ".text").pieces]
  assert first_order != other_order
}

test reverse_sections_reverses_init_array_members_before_priority_sort {
  let unit = holder([
    section(".text", abi.SHT_PROGBITS, 6, 1, 1),
    section(".init_array", abi.SHT_INIT_ARRAY, 3, 8, 16),
    section(".init_array", abi.SHT_INIT_ARRAY, 3, 8, 16),
  ])
  let layout = laid_out(unit, placement.Settings(shuffle: request.Reversed))?
  let array = chunk_named(layout, ".init_array")
  assert [piece.section for piece in array.pieces] == [3, 2]
  let plain = laid_out(unit, placement.Settings())?
  assert [piece.section for piece in chunk_named(plain, ".init_array").pieces] == [2, 3]
}

test section_start_places_sections_and_reports_overlap {
  let unit = holder([
    section(".rodata", abi.SHT_PROGBITS, 2, 1, 8192),
    section(".text", abi.SHT_PROGBITS, 6, 1, 1),
    section(".tbss", abi.SHT_NOBITS, 1027, 8, 256),
    section(".data", abi.SHT_PROGBITS, 3, 1, 1),
  ])
  var starts: Map[Int] = {}
  starts[".rodata"] = 4194304
  starts[".text"] = 8388608
  let layout = laid_out(unit, placement.Settings(section_start: starts))?
  assert chunk_named(layout, ".rodata").address == 4194304
  assert chunk_named(layout, ".text").address == 8388608
  let loads = [segment for segment in layout.segments if segment.kind == abi.PT_LOAD]
  assert loads.len() >= 2
  var sorted_loads = loads |> sort-by { |segment| segment.address }
  assert loads == sorted_loads

  var overlap: Map[Int] = {}
  overlap[".rodata"] = 4194304
  overlap[".text"] = 4198400
  let bad = failure_text(laid_out(unit, placement.Settings(section_start: overlap)))
  assert bad == "section .rodata [0x400000, 0x402000) overlaps section .text [0x401000, 0x401001)", bad
}

test section_order_places_sections_and_defines_symbols {
  let unit = holder([
    section(".rodata", abi.SHT_PROGBITS, 2, 1, 8),
    section(".fn1", abi.SHT_PROGBITS, 6, 1, 1),
    section(".fn2", abi.SHT_PROGBITS, 6, 1, 1),
    section(".text", abi.SHT_PROGBITS, 6, 1, 4),
    section(".data", abi.SHT_PROGBITS, 3, 1, 8),
    section(".bss", abi.SHT_NOBITS, 3, 8, 8),
  ])
  let order = [
    request.OrderAddress(1048576),
    request.OrderSection("EHDR"),
    request.OrderSection("PHDR"),
    request.OrderAddress(2097152),
    request.OrderSection(".fn2"),
    request.OrderGroup("TEXT"),
    request.OrderAddress(3145728),
    request.OrderSection(".fn1"),
    request.OrderGroup("RODATA"),
    request.OrderGroup("DATA"),
    request.OrderGroup("BSS"),
  ]
  let layout = laid_out(unit, placement.Settings(section_order: order))?
  assert layout.ordered
  assert layout.ehdr_address == 1048576
  assert layout.phdr_address > layout.ehdr_address
  assert layout.phdr_address < 2097152
  assert chunk_named(layout, ".fn2").address == 2097152
  assert chunk_named(layout, ".fn1").address == 3145728
  assert layout.phdr_offset > 0
  let head = layout.segments |> where .kind == abi.PT_LOAD |> sort-by { |segment| segment.address }
  assert head.len() >= 2
}

test section_order_symbols_take_the_address_of_their_token {
  let unit = holder([
    section(".rodata", abi.SHT_PROGBITS, 2, 1, 8),
    section(".text", abi.SHT_PROGBITS, 6, 1, 4),
  ])
  let order = [
    request.OrderAddress(2097152),
    request.OrderSymbol("ehdr_start"),
    request.OrderSection("EHDR"),
    request.OrderAlign(32),
    request.OrderSymbol("rodata_start"),
    request.OrderGroup("RODATA"),
    request.OrderAddress(3145728),
    request.OrderSymbol("phdr_start"),
    request.OrderSection("PHDR"),
    request.OrderAlign(4096),
    request.OrderSymbol("phdr_end"),
    request.OrderAddress(4194304),
    request.OrderSymbol("text_start"),
    request.OrderGroup("TEXT"),
    request.OrderGroup("DATA"),
    request.OrderGroup("BSS"),
  ]
  let layout = laid_out(unit, placement.Settings(section_order: order))?
  assert (layout.order_symbols.get("ehdr_start") ?? -1) == 2097152
  assert (layout.order_symbols.get("rodata_start") ?? -1) == 2097152 + 64
  assert (layout.order_symbols.get("phdr_start") ?? -1) == 3145728
  assert (layout.order_symbols.get("phdr_end") ?? -1) == 3145728 + 4096
  assert (layout.order_symbols.get("text_start") ?? -1) == 4194304
}

test section_order_reports_missing_specification_and_backward_address {
  let unit = holder([section(".text", abi.SHT_PROGBITS, 6, 1, 4), section(".rodata", abi.SHT_PROGBITS, 2, 1, 4)])
  let missing = failure_text(laid_out(unit, placement.Settings(section_order: [request.OrderGroup("TEXT")])))
  assert missing == "--section-order: missing section specification for .rodata", missing
  let backward = failure_text(laid_out(unit, placement.Settings(section_order: [
    request.OrderAddress(8388608), request.OrderGroup("TEXT"), request.OrderAddress(2097152), request.OrderGroup("RODATA"),
  ])))
  assert backward == "--section-order: address goes backward: requested 0x200000 < current 0x800004 (at token '=0x200000')", backward
}

test physical_image_base_packs_load_addresses_and_physical_symbols {
  let unit = holder([section("foo", abi.SHT_PROGBITS, 3, 8, 16), section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let layout = laid_out(unit, placement.Settings(physical_image_base: 8388608))?
  let loads = layout.segments |> where .kind == abi.PT_LOAD
  assert (loads[0].physical ?? -1) == 8388608
  let foo = chunk_named(layout, "foo")
  assert placement.physical_address(layout, foo.address) >= 8388608
  let part = boundaries.part([unit], {}, true)
  let names = [symbol.name for symbol in part.symbols]
  assert "__phys_start_foo" in names and "__phys_stop_foo" in names, names.join(",")
  assert boundaries.part([unit], {}, false).symbols.is_empty()
}

test filler_is_accepted_and_leaves_the_layout_unchanged {
  let unit = holder([section(".text", abi.SHT_PROGBITS, 6, 1, 4)])
  let plain = laid_out(unit, placement.Settings())?
  let filled = laid_out(unit, placement.Settings(filler: 254))?
  assert plain == filled
}

test high_image_base_with_separate_code_aligns_pages_twos_complement {
  let unit = holder([section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 4)])
  let layout = arrange.arrange(plan.Resolution(objects: [unit], sites: {}), request.Amd64, LIMITS, request.Static, false, segments.Options(separate_code: request.PagesSplitCode), placement.Settings(image_base: -2147483648))?
  let loads = [segment for segment in layout.segments if segment.kind == abi.PT_LOAD]
  assert loads[0].address == -2147483648
  assert loads[1].address == -2147479552, f"{loads[1].address}"
}

test section_start_thunks_a_far_arm64_branch_into_the_callers_chunk {
  let code = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, 4)
  let fn1 = section(".fn1", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, 4)
  let fn2 = section(".fn2", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, 4)
  let unit = object.Object(
    name: "t.o",  machine: request.Arm64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0), fn1, fn2, code], 
    symbols: object.columns_of_symbols([object.Symbol(name: "target", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [], [object.Relocation(offset: 0, kind: 283, symbol: 0, addend: 0)], []]), 
  )
  let resolution = symbols.resolve([unit])?
  let settings = placement.Settings(section_start: {".fn1": 268435456, ".fn2": 536870912})
  let layout = arrange.arrange(resolution, request.Arm64, LIMITS, request.Static, false, segments.Options(), settings)?
  let callers = chunk_named(layout, ".fn2")
  let target = layout.addresses[0][1] ?? -1
  assert layout.thunks.len() == 1, f"{layout.thunks.len()}"
  assert layout.thunks[0].target == target
  assert layout.thunks[0].chunk == 1
  assert layout.thunks[0].address == callers.address + layout.thunks[0].offset
  assert layout.thunks[0].name == "target$thunk0", layout.thunks[0].name
}

test gnu_linkonce_sections_merge_into_their_stems {
  let unit = holder([
    section(".gnu.linkonce.t.foo", abi.SHT_PROGBITS, 6, 1, 1),
    section(".gnu.linkonce.t.baz", abi.SHT_PROGBITS, 6, 1, 2),
    section(".gnu.linkonce.d.bar", abi.SHT_PROGBITS, 3, 1, 3),
    section(".gnu.linkonce.d.rel.ro.ptr", abi.SHT_PROGBITS, 3, 1, 4),
  ])
  let layout = laid_out(unit, placement.Settings())?
  let names = [chunk.name for chunk in layout.chunks]
  assert ".gnu.linkonce.t" in names, names.join(",")
  assert ".gnu.linkonce.d" in names, names.join(",")
  assert ".gnu.linkonce.d.rel.ro" in names, names.join(",")
  assert ".gnu.linkonce.t.foo" not in names
  assert chunk_named(layout, ".gnu.linkonce.t").size == 3
  assert chunk_named(layout, ".gnu.linkonce.d").size == 3
  assert chunk_named(layout, ".gnu.linkonce.d.rel.ro").size == 4
}
