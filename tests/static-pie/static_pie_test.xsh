use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.linker.dynamic
use src.linker.relative
use src.linker.staticpie

const R_X86_64_64 = 1
const R_X86_64_32 = 10
const R_X86_64_PC32 = 2
const RELATIVE = 8
const PAGE = 4096

pure section(name: Str, kind: Int, flags: Int, size: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: bytes.zero(size) ?? b"")
}

pure data(name: Str, size: Int) -> object.Section {
  section(name, abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, size)
}

pure null_section() -> object.Section {
  object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure symbol(name: Str, bind: Int, place: object.Place, value: Int) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

pure local_symbols() -> List[object.Symbol] {
  [symbol("", abi.STB_LOCAL, object.Absolute, 0), symbol("buffer", abi.STB_LOCAL, object.InSection(1), 16)]
}

# Section 1 is .data. Symbols: the null symbol, a local in .data, a global defined in .data, an absolute global, a weak name nothing defines.
pure holder(flags_of_data: Int, entries: List[object.Relocation]) -> object.Object {
  let symbols = local_symbols() + [
    symbol("pointer", abi.STB_GLOBAL, object.InSection(1), 8),
    symbol("constant", abi.STB_GLOBAL, object.Absolute, 77),
    symbol("missing", abi.STB_WEAK, object.Undefined, 0),
  ]
  let unit_section = section(".data", abi.SHT_PROGBITS, flags_of_data, 32)
  object.Object(name: "t.o",  machine: request.Amd64,  sections: [null_section(), unit_section],  symbols: object.columns_of_symbols(symbols),  first_global: 2,  relocations: object.columns_of_relocation_sections([[], entries]))
}

pure sites_of(unit: object.Object) -> Map[plan.Site] {
  {pointer: plan.Site(object: 0, symbol: 2), constant: plan.Site(object: 0, symbol: 3)}
}

pure no_parts() -> object.Object {
  object.Object(name: "<linker>",  machine: request.Amd64,  sections: [null_section()],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[]]))
}

pure writable() -> Int {
  abi.SHF_ALLOC + abi.SHF_WRITE
}

pure find(entries: List[dynamic.Entry], tag: Int) -> Int {
  var found = 0
  for entry in entries {
    if entry.tag == tag { found += 1 }
  }
  found
}

test entries_list_the_tags_of_a_static_pie_in_order {
  let facts = dynamic.Facts(relocations: 3, arrays: {".init_array": true, ".fini_array": true}, init: true, fini: false, now: true, spare: 2)
  let entries = dynamic.static_pie_entries(facts)
  assert [entry.tag for entry in entries] == [7, 8, 9, 1879048185, 25, 27, 26, 28, 12, 30, 1879048187, 21, 0, 0, 0]
  assert entries[0].value == dynamic.Address(".rela.dyn")
  assert entries[1].value == dynamic.Constant(72)
  assert entries[5].value == dynamic.Size(".init_array")
  assert entries[8].value == dynamic.Defined("_init")
  assert entries[9].value == dynamic.Constant(8)
  assert entries[10].value == dynamic.Constant(134217729)
}

test a_static_pie_without_relocations_or_arrays_has_only_flags_and_debug {
  let facts = dynamic.Facts(relocations: 0, arrays: {}, init: false, fini: false, now: false, spare: 5)
  let entries = dynamic.static_pie_entries(facts)
  assert [entry.tag for entry in entries] == [1879048187, 21, 0, 0, 0, 0, 0, 0]
  assert find(entries, 7) == 0
}

test the_dynamic_section_fills_addresses_and_sizes_with_relocations {
  let entries = [
    dynamic.Entry(tag: 7, value: dynamic.Address(".rela.dyn")),
    dynamic.Entry(tag: 8, value: dynamic.Constant(48)),
    dynamic.Entry(tag: 25, value: dynamic.Address(".init_array")),
    dynamic.Entry(tag: 27, value: dynamic.Size(".init_array")),
    dynamic.Entry(tag: 26, value: dynamic.Address(".init_array")),
    dynamic.Entry(tag: 0, value: dynamic.Constant(0)),
  ]
  match dynamic.part(entries, request.Amd64, false) {
    Ok(part) => {
      assert part.sections.len() == 1
      assert part.sections[0].kind == abi.SHT_DYNAMIC
      assert part.sections[0].size == 96
      assert part.sections[0].data.len() == 96
      assert part.sections[0].data.slice(24, length: 8) == b"\x30\0\0\0\0\0\0\0"
      assert part.relocations == [[
        object.Relocation(offset: 8, kind: R_X86_64_64, symbol: 0, addend: 0),
        object.Relocation(offset: 40, kind: R_X86_64_64, symbol: 1, addend: 0),
        object.Relocation(offset: 56, kind: R_X86_64_64, symbol: 2, addend: 0),
        object.Relocation(offset: 72, kind: R_X86_64_64, symbol: 1, addend: 0),
      ]]
      assert part.symbols.len() == 4
      assert part.symbols[0].place == object.ChunkStart(".rela.dyn")
      assert part.symbols[2].place == object.ChunkSize(".init_array")
      assert part.symbols[3].name == "_DYNAMIC"
      assert part.symbols[3].place == object.InSection(0)
    }
    Err(_) => assert false
  }
}

test an_input_that_defines_the_table_symbol_keeps_it {
  match dynamic.part([dynamic.Entry(tag: 0, value: dynamic.Constant(0))], request.Amd64, true) {
    Ok(part) => assert part.symbols.is_empty()
    Err(_) => assert false
  }
}

test absolute_addresses_become_relative_entries {
  let unit = holder(writable(), [
    object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 1, addend: 4),
    object.Relocation(offset: 8, kind: R_X86_64_64, symbol: 2, addend: 0),
    object.Relocation(offset: 16, kind: R_X86_64_64, symbol: 3, addend: 0),
    object.Relocation(offset: 24, kind: R_X86_64_64, symbol: 4, addend: 0),
    object.Relocation(offset: 28, kind: R_X86_64_PC32, symbol: 1, addend: 0),
  ])
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, false) {
    Ok(table) => {
      assert table.count == 2
      let section = table.part.sections[0]
      assert section.name == ".rela.dyn"
      assert section.kind == abi.SHT_RELA
      assert section.size == 48
      assert section.entry_size == 24
      assert section.data.slice(8, length: 8) == b"\x08\0\0\0\0\0\0\0"
      assert section.data.slice(32, length: 8) == b"\x08\0\0\0\0\0\0\0"
      assert [entry.offset for entry in table.part.relocations[0]] == [0, 16, 24, 40]
      assert [entry.addend for entry in table.part.relocations[0]] == [0, 4, 8, 0]
      assert [entry.name for entry in table.part.symbols] == ["", "", "pointer"]
      assert table.part.symbols[1].value == 16
      assert table.part.symbols[1].place == object.InObject(0, 1)
    }
    Err(_) => assert false
  }
}

test a_static_pie_with_no_absolute_address_has_no_table {
  let unit = holder(writable(), [object.Relocation(offset: 0, kind: R_X86_64_PC32, symbol: 1, addend: 0)])
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, false) {
    Ok(table) => {
      assert table.count == 0
      assert table.part.sections.is_empty()
    }
    Err(_) => assert false
  }
}

test a_name_a_later_part_defines_is_an_address {
  let unit = holder(writable(), [object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 4, addend: 0)])
  match relative.part([unit], no_parts(), ["missing"], sites_of(unit), request.Amd64, false) {
    Ok(table) => assert table.count == 1
    Err(_) => assert false
  }
}

test a_narrow_absolute_address_is_refused_and_names_fpic {
  let unit = holder(writable(), [object.Relocation(offset: 17, kind: R_X86_64_32, symbol: 1, addend: 0)])
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, false) {
    Ok(_) => assert false
    Err(problem) => {
      assert problem.message == "t.o:(.data): R_X86_64_32 relocation at offset 0x11 against symbol `buffer' can not be used; recompile with -fPIC"
    }
  }
}

test a_narrow_absolute_value_needs_no_relocation {
  let unit = holder(writable(), [object.Relocation(offset: 0, kind: R_X86_64_32, symbol: 3, addend: 0)])
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, true) {
    Ok(table) => assert table.count == 0
    Err(_) => assert false
  }
}

test an_address_in_a_read_only_section_is_refused {
  let unit = holder(abi.SHF_ALLOC, [object.Relocation(offset: 0, kind: R_X86_64_64, symbol: 1, addend: 0)])
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, true) {
    Ok(_) => assert false
    Err(problem) => assert problem.message.starts_with("t.o:(.data): absolute address in a read-only section relocation")
  }
  match relative.part([unit], no_parts(), [], sites_of(unit), request.Amd64, false) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "unsupported: t.o:(.data): text relocation"
  }
}

pure app() -> object.Object {
  let sections = [
    null_section(),
    section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16),
    data(".data", 16),
    data(".data.rel.ro.local", 24),
    section(".bss", abi.SHT_NOBITS, writable(), 8),
    section(".init_array", abi.SHT_INIT_ARRAY, writable(), 8),
  ]
  object.Object(name: "app.o",  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols([symbol("", abi.STB_LOCAL, object.Absolute, 0)]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[] for _ in sections]))
}

pure linker_sections() -> object.Object {
  let sections = [
    null_section(),
    {...section(".rela.dyn", abi.SHT_RELA, abi.SHF_ALLOC, 48), entry_size: 24},
    {...section(".dynamic", abi.SHT_DYNAMIC, writable(), 32), entry_size: 16},
    data(".got", 16),
  ]
  object.Object(name: "<linker>",  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols([symbol("", abi.STB_LOCAL, object.Absolute, 0)]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[] for _ in sections]))
}

pure chunk_named(layout: plan.Layout, name: Str) -> plan.Chunk {
  let found = layout.chunks |> where .name == name
  found[0]
}

test a_static_pie_is_laid_out_from_zero_with_the_relro_region_first_and_page_aligned {
  let resolution = plan.Resolution(objects: [app(), linker_sections()], sites: {})
  match arrange.arrange(resolution, request.Amd64, request.Limits(), request.StaticPie) {
    Ok(layout) => {
      assert [chunk.name for chunk in layout.chunks] == [".rela.dyn", ".text", ".data.rel.ro", ".dynamic", ".init_array", ".got", ".relro_padding", ".data", ".bss"]
      assert layout.segments[0].kind == abi.PT_PHDR
      assert layout.segments[1].kind == abi.PT_LOAD
      assert layout.segments[1].address == 0
      let kinds = [segment.kind for segment in layout.segments]
      assert abi.PT_DYNAMIC in kinds
      assert abi.PT_GNU_STACK in kinds
      assert kinds[kinds.len() - 1] == abi.PT_GNU_RELRO
      let relro = (layout.segments |> where .kind == abi.PT_GNU_RELRO)[0]
      let dynamic = chunk_named(layout, ".dynamic")
      let first = chunk_named(layout, ".data.rel.ro")
      let got = chunk_named(layout, ".got")
      let plain = chunk_named(layout, ".data")
      assert relro.address == first.address
      assert relro.file_size <= relro.memory_size
      assert dynamic.address >= relro.address
      assert (relro.address + relro.memory_size) % PAGE == 0
      assert got.address + got.size <= relro.address + relro.memory_size
      # The donor pads the read-only region to the page end and advances a full page from the last relro
      # chunk's end, so the next writable section keeps its place in the page and its file offset in step.
      let closed = got.address + got.size
      let pad = chunk_named(layout, ".relro_padding")
      assert pad.kind == abi.SHT_NOBITS
      assert pad.address == closed
      assert pad.address + pad.size == relro.address + relro.memory_size
      assert plain.address == arrange.align_up(arrange.align_up(closed, PAGE) + closed % PAGE, plain.align)
      assert plain.address >= relro.address + relro.memory_size
      assert plain.offset % PAGE == plain.address % PAGE
      assert chunk_named(layout, ".rela.dyn").entry_size == 24
      assert dynamic.entry_size == 16
    }
    Err(_) => assert false
  }
}

test a_static_pie_with_tls_keeps_the_whole_relro_region {
  let tls = abi.SHF_TLS
  let sections = [
    null_section(),
    section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16),
    section(".tdata", abi.SHT_PROGBITS, writable() + tls, 16),
    section(".tbss", abi.SHT_NOBITS, writable() + tls, 16),
    data(".data.rel.ro.local", 24),
    data(".data", 16),
    section(".bss", abi.SHT_NOBITS, writable(), 8),
    section(".init_array", abi.SHT_INIT_ARRAY, writable(), 8),
  ]
  let app = object.Object(name: "tls.o",  machine: request.Amd64,  sections: sections,  symbols: object.columns_of_symbols([symbol("", abi.STB_LOCAL, object.Absolute, 0)]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[] for _ in sections]))
  let resolution = plan.Resolution(objects: [app, linker_sections()], sites: {})
  match arrange.arrange(resolution, request.Amd64, request.Limits(), request.StaticPie) {
    Ok(layout) => {
      let relro = (layout.segments |> where .kind == abi.PT_GNU_RELRO)[0]
      let got = chunk_named(layout, ".got")
      let dynamic = chunk_named(layout, ".dynamic")
      let first = chunk_named(layout, ".tdata")
      assert relro.address == first.address
      assert relro.file_size <= relro.memory_size, f"{relro.file_size} > {relro.memory_size}"
      assert dynamic.address >= relro.address
      assert got.address + got.size <= relro.address + relro.memory_size
      assert (relro.address + relro.memory_size) % PAGE == 0
      let plain = chunk_named(layout, ".data")
      var closed = relro.address
      for index in range(layout.chunks.len()) {
        if layout.chunks[index].name == ".data" and index > 1 and layout.chunks[index - 1].name == ".relro_padding" {
          let before = layout.chunks[index - 2]
          closed = before.address + before.size
        }
      }
      assert plain.address == arrange.align_up(arrange.align_up(closed, PAGE) + closed % PAGE, plain.align)
    }
    Err(_) => assert false
  }
}

test a_static_executable_keeps_its_base_and_gets_the_relro_region {
  let resolution = plan.Resolution(objects: [app()], sites: {})
  match arrange.arrange(resolution, request.Amd64, request.Limits(), request.Static) {
    Ok(layout) => {
      let first_load = (layout.segments |> where .kind == abi.PT_LOAD)[0]
      assert first_load.address == 2097152
      assert [segment.kind for segment in layout.segments |> where .kind != abi.PT_LOAD] == [abi.PT_PHDR, abi.PT_GNU_STACK, abi.PT_GNU_RELRO]
      assert [chunk.name for chunk in layout.chunks] == [".text", ".data.rel.ro", ".init_array", ".relro_padding", ".data", ".bss"]
      let relro = (layout.segments |> where .kind == abi.PT_GNU_RELRO)[0]
      let pad = chunk_named(layout, ".relro_padding")
      let data = chunk_named(layout, ".data")
      assert relro.address == chunk_named(layout, ".data.rel.ro").address
      assert relro.address + relro.memory_size == pad.address + pad.size
      assert (relro.address + relro.memory_size) % PAGE == 0
      assert relro.flags == abi.PF_R
      assert pad.address < data.address and data.address < relro.address + relro.memory_size + PAGE
    }
    Err(_) => assert false
  }
}

pure link_facts() -> dynamic.LinkFacts {
  dynamic.LinkFacts(
    needed: [], soname: null, runpath_tag: null, runpath: null, auxiliary: [], filter: [], audit: null, depaudit: null,
    rela_count: 0, relative_count: 0, plt_count: 0, hash: false, gnu_hash: false, got_plt: false,
    init: false, fini: false, init_name: "_init", fini_name: "_fini",
    now: false, origin: false, global: false, initfirst: false, interpose: false, nodefaultlib: false, nodump: false,
    pie: false, debug: false, spare: 0,
  )
}

test link_entries_name_init_fini_and_set_the_requested_flags {
  let facts = {
    ...link_facts(), init: true, init_name: "foo", fini: true, fini_name: "bar",
    now: true, origin: true, global: true, initfirst: true, interpose: true, nodefaultlib: true, nodump: true, pie: true, debug: true,
  }
  let entries = dynamic.link_entries(facts)
  assert [entry.tag for entry in entries] == [6, 11, 5, 10, 12, 13, 30, 1879048187, 21, 0]
  assert entries[4].value == dynamic.Defined("foo")
  assert entries[5].value == dynamic.Defined("bar")
  assert entries[6].value == dynamic.Constant(9)
  assert entries[7].value == dynamic.Constant(134225059)
  assert entries[8].value == dynamic.Constant(0)
}

test link_entries_carry_rpath_soname_audit_auxiliary_and_filter {
  let facts = {
    ...link_facts(), needed: [10, 20], runpath_tag: 29, runpath: 40, soname: 30,
    auxiliary: [50], audit: 60, depaudit: 70, filter: [80],
  }
  let entries = dynamic.link_entries(facts)
  assert [entry.tag for entry in entries] == [1, 1, 29, 14, 2147483645, 1879047932, 1879047931, 2147483647, 6, 11, 5, 10, 0]
  let values = [entry.value for entry in entries]
  assert values[0..8] == [
    dynamic.Constant(10), dynamic.Constant(20), dynamic.Constant(40), dynamic.Constant(30),
    dynamic.Constant(50), dynamic.Constant(60), dynamic.Constant(70), dynamic.Constant(80),
  ]
}

test a_static_pie_gives_the_dynamic_section_a_dynstr_table_to_link {
  let wanted = request.Request(inputs: [], limits: request.Limits(), output_kind: request.StaticPie)
  match staticpie.parts([], no_parts(), {}, request.Amd64, wanted) {
    Ok(parts) => {
      assert parts.len() == 3
      assert parts[2].sections.len() == 1
      let dynstr = parts[2].sections[0]
      assert dynstr.name == ".dynstr"
      assert dynstr.kind == abi.SHT_STRTAB
      assert dynstr.flags == abi.SHF_ALLOC
      assert dynstr.data == b"\0"
      assert parts[2].relocations.len() == 1
    }
    Err(_) => assert false
  }
}

test a_read_only_dynamic_section_has_no_write_flag {
  match dynamic.part([dynamic.Entry(tag: 0, value: dynamic.Constant(0))], request.Amd64, false, false) {
    Ok(part) => assert part.sections[0].flags == abi.SHF_ALLOC
    Err(_) => assert false
  }
}
