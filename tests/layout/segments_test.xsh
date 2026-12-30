use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.image
use src.layout.arrange
use src.layout.placement
use src.layout.segments
use src.report.mapfile

const LIMITS = request.Limits()
const BASE = 2097152
const R = abi.PF_R
const W = abi.PF_W
const X = abi.PF_X
const RW = abi.PF_R + abi.PF_W
const RX = abi.PF_R + abi.PF_X
const RWE = abi.PF_R + abi.PF_W + abi.PF_X
const TEXT = abi.SHF_ALLOC + abi.SHF_EXECINSTR
const DATA = abi.SHF_ALLOC + abi.SHF_WRITE
const READONLY = abi.SHF_ALLOC
const UNLOADED = abi.SHF_MERGE + abi.SHF_STRINGS

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size) ?? b"" }
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure text_section(name: Str, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: TEXT, align: 16, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure resolution(sections: List[object.Section]) -> plan.Resolution {
  let unit = object.Object(name: "t.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0, 1, 0)] + sections,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[] for _ in range(sections.len() + 1)]))
  plan.Resolution(objects: [unit], sites: {})
}

pure laid_out(sections: List[object.Section], machine: request.Machine, options: segments.Options, kind: request.OutputKind = request.Static, settings: placement.Settings = placement.Settings()) -> plan.Layout {
  match arrange.arrange(resolution(sections), machine, LIMITS, kind, false, options, settings) {
    Ok(layout) => layout
    Err(problem) => {
      assert false, problem.message
      plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0)
    }
  }
}

pure chunk(layout: plan.Layout, name: Str) -> plan.Chunk {
  let found = layout.chunks |> where .name == name
  assert found.len() == 1, f"{name} is {found.len()} chunks"
  found[0]
}

pure loads(layout: plan.Layout) -> List[plan.Segment] {
  [segment for segment in layout.segments if segment.kind == abi.PT_LOAD]
}

pure four_sections() -> List[object.Section] {
  [
    section(".rodata", abi.SHT_PROGBITS, READONLY, 1, 16),
    section(".text", abi.SHT_PROGBITS, TEXT, 16, 8),
    section(".data", abi.SHT_PROGBITS, DATA, 8, 8),
    section(".bss", abi.SHT_NOBITS, DATA, 8, 32),
  ]
}

test the_page_size_defaults_by_processor_and_follows_z_max_page_size {
  let amd64 = segments.policy(request.Amd64, segments.Options())?
  assert amd64.page == 4096
  let arm64 = segments.policy(request.Arm64, segments.Options())?
  assert arm64.page == 65536
  let wide = segments.policy(request.Amd64, segments.Options(max_page_size: 65536))?
  assert wide.page == 65536
  match segments.policy(request.Amd64, segments.Options(max_page_size: 3000)) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "-z max-page-size 3000: value must be a power of 2"
  }
}

test segment_flags_follow_write_exec_and_the_shaping_options {
  let chunk = plan.Chunk(name: ".x", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC, align: 1, address: 0, offset: 0, size: 1, pieces: [])
  let plain = segments.policy(request.Amd64, segments.Options())?
  assert segments.flags_of(READONLY, plain) == R
  assert segments.flags_of(TEXT, plain) == RX
  assert segments.flags_of(DATA, plain) == RW
  assert segments.flags_of(TEXT + abi.SHF_WRITE, plain) == RWE
  assert segments.header_flags(plain) == R
  let merged = segments.policy(request.Amd64, segments.Options(rosegment: false))?
  assert segments.flags_of(READONLY, merged) == RX
  assert segments.flags_of(TEXT, merged) == RX
  assert segments.flags_of(DATA, merged) == RW
  assert segments.header_flags(merged) == RX
  let only = segments.policy(request.Amd64, segments.Options(execute_only: true))?
  assert segments.flags_of(TEXT, only) == X
  assert segments.flags_of(READONLY, only) == R
  let omagic = segments.policy(request.Amd64, segments.Options(omagic: true))?
  assert segments.flags_of(READONLY, omagic) == RWE
  assert segments.flags_of(DATA, omagic) == RWE
  assert segments.flags(chunk, plain) == R
}

test note_segments_take_the_shaping_flags {
  let sections = [section(".note.x", abi.SHT_NOTE, READONLY, 4, 20)]
  let plain = laid_out(sections, request.Amd64, segments.Options())
  let plain_note = (plain.segments |> where .kind == abi.PT_NOTE)[0]
  assert plain_note.flags == R
  let note_chunk = chunk(plain, ".note.x")
  assert plain_note.offset == note_chunk.offset
  assert plain_note.address == note_chunk.address
  assert plain_note.file_size == 20
  let merged = laid_out(sections, request.Amd64, segments.Options(rosegment: false))
  let merged_note = (merged.segments |> where .kind == abi.PT_NOTE)[0]
  assert merged_note.flags == RX
  let magic = laid_out(sections, request.Amd64, segments.Options(omagic: true))
  let magic_note = (magic.segments |> where .kind == abi.PT_NOTE)[0]
  assert magic_note.flags == RWE
}

test execute_only_refuses_a_writable_executable_section {
  let only = segments.policy(request.Amd64, segments.Options(execute_only: true))?
  let bad = plan.Chunk(name: ".code", kind: abi.SHT_PROGBITS, flags: TEXT + abi.SHF_WRITE, align: 1, address: 0, offset: 0, size: 1, pieces: [])
  match segments.check([bad], only) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--execute-only is not compatible with writable section: .code"
  }
  let good = plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: TEXT, align: 1, address: 0, offset: 0, size: 1, pieces: [])
  assert segments.check([good], only) is Ok(_)
}

test address_transitions_match_the_donor_rules {
  let overlap = segments.policy(request.Amd64, segments.Options())?
  let moved = segments.advance(R, RX, BASE + 304, 304, overlap)
  assert moved.address == BASE + 4400
  assert moved.offset == 304
  let aligned = segments.advance(R, RX, BASE + 0, 0, overlap)
  assert aligned.address == BASE
  assert aligned.offset == 0
  let code = segments.policy(request.Amd64, segments.Options(separate_code: request.PagesSplitCode))?
  let split = segments.advance(R, RX, BASE + 304, 304, code)
  assert split.address == BASE + 4096
  assert split.offset == 4096
  let same_x = segments.advance(RX, RWE, BASE + 28680, 4104, code)
  assert same_x.address == BASE + 32776
  assert same_x.offset == 4104
  let all = segments.policy(request.Amd64, segments.Options(separate_code: request.PagesSplitAll))?
  let all_moved = segments.advance(RX, RWE, BASE + 28680, 4104, all)
  assert all_moved.address == BASE + 32768
  assert all_moved.offset == 8192
  let packed = segments.policy(request.Amd64, segments.Options(nmagic: true))?
  let still = segments.advance(R, RX, BASE + 304, 304, packed)
  assert still.address == BASE + 304
  assert still.offset == 304
}

test the_stack_segment_takes_its_flags_and_size_from_the_request {
  let plain = segments.policy(request.Amd64, segments.Options())?
  let marker = segments.stack(plain)
  assert marker.kind == abi.PT_GNU_STACK
  assert marker.flags == RW
  assert marker.memory_size == 0
  assert marker.align == 1
  let exec = segments.policy(request.Amd64, segments.Options(z_execstack: true, z_stack_size: 9437184))?
  let wide = segments.stack(exec)
  assert wide.flags == RWE
  assert wide.memory_size == 9437184
  assert wide.align == 1
}

test the_note_gnu_stack_controls_execstack_if_needed_and_warns {
  let exec_note = section(".note.GNU-stack", abi.SHT_PROGBITS, abi.SHF_EXECINSTR, 1, 0)
  let plain_note = section(".note.GNU-stack", abi.SHT_PROGBITS, 0, 1, 0)
  let exec_unit = object.Object(name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0, 1, 0), exec_note],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]))
  let plain_unit = object.Object(name: "b.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0, 1, 0), plain_note],  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]))
  assert segments.needs_executable_stack([exec_unit])
  assert !segments.needs_executable_stack([plain_unit])
  let base = request.Request(inputs: [], limits: LIMITS)
  let needed = segments.for_request({...base, z_execstack_if_needed: true}, true)
  assert needed.z_execstack
  let not_needed = segments.for_request({...base, z_execstack_if_needed: true}, false)
  assert !not_needed.z_execstack
  let forced = segments.for_request({...base, z_execstack: true}, false)
  assert forced.z_execstack
  let warned = segments.execstack_warnings(base, [exec_unit, plain_unit])
  assert warned.len() == 1
  assert warned[0].starts_with("a.o: this file may cause a segmentation fault because it requires an executable stack.")
  assert segments.execstack_warnings({...base, z_execstack: true}, [exec_unit]).is_empty()
  assert segments.execstack_warnings({...base, z_execstack_if_needed: true}, [exec_unit]).is_empty()
  assert segments.execstack_warnings(base, [plain_unit]).is_empty()
}

test default_static_segments_keep_file_offsets_compact_and_shift_addresses {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options())
  assert [chunk.name for chunk in layout.chunks] == [".rodata", ".text", ".data", ".bss"]
  let found = loads(layout)
  assert found.len() == 3
  assert [segment.flags for segment in found] == [R, RX, RW]
  assert found[0].offset == 0 and found[0].address == BASE
  let header_size = 64 + 56 * layout.segments.len()
  assert found[0].file_size == header_size + 16
  assert found[0].memory_size == header_size + 16
  let rodata = chunk(layout, ".rodata")
  assert rodata.address == BASE + header_size
  assert rodata.offset == header_size
  let text = chunk(layout, ".text")
  assert text.offset == arrange.align_up(header_size + 16, 16)
  assert text.address == BASE + text.offset + 4096
  let data = chunk(layout, ".data")
  assert data.offset == text.offset + 8
  assert data.address == BASE + data.offset + 8192
  let bss = chunk(layout, ".bss")
  assert bss.offset == data.offset + 8
  assert bss.address == data.address + 8
  assert found[2].file_size == 8
  assert found[2].memory_size == 40
  assert layout.file_size == data.offset + 8
  let stack = layout.segments[layout.segments.len() - 1]
  assert stack.kind == abi.PT_GNU_STACK and stack.flags == RW and stack.align == 1
}

test max_page_size_changes_the_page_used_for_every_segment {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options(max_page_size: 65536))
  let found = loads(layout)
  for segment in found { assert segment.align == 65536 }
  let header_size = 64 + 56 * layout.segments.len()
  let text = chunk(layout, ".text")
  assert text.offset == arrange.align_up(header_size + 16, 16)
  assert text.address == BASE + text.offset + 65536
  let data = chunk(layout, ".data")
  assert data.offset == text.offset + 8
  assert data.address == BASE + data.offset + 131072
  let arm = laid_out(four_sections(), request.Arm64, segments.Options())
  let arm_loads = loads(arm)
  for segment in arm_loads { assert segment.align == 65536 }
  let arm_header = 64 + 56 * arm.segments.len()
  let arm_text = chunk(arm, ".text")
  assert arm_text.offset == arrange.align_up(arm_header + 16, 16)
  assert arm_text.address == BASE + arm_text.offset + 65536
}

test a_static_base_must_be_a_multiple_of_the_page_size {
  match arrange.arrange(resolution(four_sections()), request.Amd64, LIMITS, request.Static, false, segments.Options(max_page_size: 4194304)) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "-image-base must be a multiple of -max-page-size"
  }
}

test separate_code_aligns_both_address_and_offset_at_an_exec_boundary {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options(separate_code: request.PagesSplitCode))
  let header_size = 64 + 56 * layout.segments.len()
  let rodata = chunk(layout, ".rodata")
  assert rodata.address == BASE + header_size
  let text = chunk(layout, ".text")
  assert text.address == BASE + 4096
  assert text.offset == 4096
  let data = chunk(layout, ".data")
  assert data.address == BASE + 8192
  assert data.offset == 8192
  let found = loads(layout)
  assert found.len() == 3
  assert [segment.flags for segment in found] == [R, RX, RW]
  assert found[1].offset == 4096 and found[1].address == BASE + 4096
  assert found[2].offset == 8192 and found[2].address == BASE + 8192
  let all_layout = laid_out(four_sections(), request.Amd64, segments.Options(separate_code: request.PagesSplitAll))
  assert chunk(all_layout, ".text").address == BASE + 4096
  assert chunk(all_layout, ".text").offset == 4096
  let packed = laid_out(four_sections(), request.Amd64, segments.Options(separate_code: request.PagesOverlap))
  let packed_text = chunk(packed, ".text")
  assert packed_text.offset == arrange.align_up(header_size + 16, 16)
  assert packed_text.address == BASE + packed_text.offset + 4096
}

test no_rosegment_merges_read_only_data_into_the_executable_segment {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options(rosegment: false))
  let found = loads(layout)
  assert found.len() == 2
  assert [segment.flags for segment in found] == [RX, RW]
  assert found[0].offset == 0 and found[0].address == BASE
  let rodata = chunk(layout, ".rodata")
  let text = chunk(layout, ".text")
  let data = chunk(layout, ".data")
  assert text.address == BASE + arrange.align_up(64 + 56 * layout.segments.len() + 16, 16)
  assert data.address == text.address + 8 + 4096
}

test a_zero_filled_only_segment_keeps_its_offset_congruent_and_has_no_file_size {
  let sections = [section(".text", abi.SHT_PROGBITS, TEXT, 16, 9), section(".bss", abi.SHT_NOBITS, DATA, 16, 4096)]
  let layout = laid_out(sections, request.Amd64, segments.Options())
  let found = loads(layout)
  assert found.len() == 3
  let zero = found[2]
  assert zero.flags == RW
  assert zero.file_size == 0
  assert zero.memory_size == 4096
  assert zero.address % 4096 == zero.offset % 4096
  assert (zero.address - zero.offset) % zero.align == 0
  let bss = chunk(layout, ".bss")
  assert bss.address == zero.address
}

test execute_only_reduces_the_code_segment_to_execute {
  let sections = [section(".rodata", abi.SHT_PROGBITS, READONLY, 1, 16), section(".text", abi.SHT_PROGBITS, TEXT, 16, 8)]
  let layout = laid_out(sections, request.Amd64, segments.Options(execute_only: true))
  let found = loads(layout)
  assert found.len() == 2
  assert [segment.flags for segment in found] == [R, X]
  match arrange.arrange(resolution([section(".code", abi.SHT_PROGBITS, TEXT + abi.SHF_WRITE, 1, 8)]), request.Amd64, LIMITS, request.Static, false, segments.Options(execute_only: true)) {
    Ok(_) => assert false
    Err(problem) => assert problem.message == "--execute-only is not compatible with writable section: .code"
  }
}

test omagic_puts_everything_in_one_read_write_execute_segment {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options(omagic: true))
  let found = loads(layout)
  assert found.len() == 1
  assert found[0].flags == RWE
  assert found[0].offset == 0 and found[0].address == BASE
  assert found[0].align == 16
  assert found[0].file_size == layout.file_size
  let rodata = chunk(layout, ".rodata")
  let text = chunk(layout, ".text")
  let data = chunk(layout, ".data")
  let bss = chunk(layout, ".bss")
  assert text.offset == arrange.align_up(rodata.offset + 16, 16)
  assert text.address == BASE + text.offset
  assert data.address == text.address + 8
  assert bss.address == data.address + 8
  assert found[0].memory_size == bss.address + 32 - BASE
  assert segments.has_rwx(layout.segments)
  assert layout.segments[layout.segments.len() - 1].kind == abi.PT_GNU_STACK
  assert layout.segments[layout.segments.len() - 1].flags == RW
}

test nmagic_packs_sections_without_page_alignment_and_disables_relro {
  let layout = laid_out(four_sections(), request.Amd64, segments.Options(nmagic: true))
  let found = loads(layout)
  assert found.len() == 3
  assert [segment.flags for segment in found] == [R, RX, RW]
  assert found[0].align == 8
  assert found[1].align == 16
  assert found[2].align == 8
  let text = chunk(layout, ".text")
  let data = chunk(layout, ".data")
  assert text.address - text.offset == BASE
  assert data.address - data.offset == BASE
  let relro_sections = [section(".data.rel.ro", abi.SHT_PROGBITS, DATA, 8, 8), section(".text", abi.SHT_PROGBITS, TEXT, 16, 8)]
  let enabled = laid_out(relro_sections, request.Amd64, segments.Options(), request.StaticPie)
  assert (enabled.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
  let packed = laid_out(relro_sections, request.Amd64, segments.Options(nmagic: true), request.StaticPie)
  assert !(packed.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
  let magic = laid_out(relro_sections, request.Amd64, segments.Options(omagic: true), request.StaticPie)
  assert !(magic.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
}

test execstack_and_stack_size_reach_the_layout {
  let exec = laid_out(four_sections(), request.Amd64, segments.Options(z_execstack: true))
  let stack = exec.segments[exec.segments.len() - 1]
  assert stack.kind == abi.PT_GNU_STACK and stack.flags == RWE
  let large = laid_out(four_sections(), request.Amd64, segments.Options(z_stack_size: 9437184))
  let wide = large.segments[large.segments.len() - 1]
  assert wide.flags == RW and wide.memory_size == 9437184 and wide.align == 1
}

test spare_program_headers_are_reserved_and_written_as_null_entries {
  let sections = [section(".text", abi.SHT_PROGBITS, TEXT, 16, 8)]
  let layout = laid_out(sections, request.Amd64, segments.Options(spare_program_headers: 2))
  assert layout.segments.len() == 6
  assert layout.segments[0].kind == abi.PT_PHDR
  assert layout.segments[0].memory_size == 56 * layout.segments.len()
  assert layout.segments[1].memory_size == 64 + 56 * layout.segments.len()
  assert layout.segments[3].kind == abi.PT_GNU_STACK
  assert layout.segments[4].kind == 0 and layout.segments[4].flags == 0 and layout.segments[4].align == 0
  assert layout.segments[5].kind == 0 and layout.segments[5].flags == 0 and layout.segments[5].align == 0
  let built = image.image(resolution(sections), layout, request.Amd64, BASE + 64 + 56 * 6, true)?
  assert (bytes.unpack_le(built, width: 2, offset: 56) ?? -1) == 6
  assert (bytes.unpack_le(built, width: 8, offset: 32) ?? -1) == 64
  for spare in [4, 5] {
    let null_at = 64 + spare * 56
    for at in range(56) {
      assert (built.byte_at(null_at + at) ?? -1) == 0
    }
  }
}

test oformat_binary_writes_only_loaded_contents_without_headers {
  let data = b"\x90\x91\x92\x93\x94\x95\x96\x97"
  let unit_sections = [text_section(".text", data), section(".debug_info", abi.SHT_PROGBITS, UNLOADED, 1, 4)]
  let res = resolution(unit_sections)
  let layout = arrange.arrange(res, request.Amd64, LIMITS, request.Static, false, segments.Options(binary: true))?
  assert layout.chunks.len() == 1
  assert layout.chunks[0].name == ".text"
  assert layout.chunks[0].offset == 0
  assert layout.chunks[0].address == BASE
  assert layout.segments.is_empty()
  assert layout.file_size == 8
  let out = image.image(res, layout, request.Amd64, BASE, true, binary: true)?
  assert out == data
  let normal = arrange.arrange(res, request.Amd64, LIMITS)?
  let elf = image.image(res, normal, request.Amd64, BASE, true)?
  assert elf.starts_with(b"\x7fELF")
}

test a_binary_map_lists_only_the_raw_contents {
  let unit_sections = [text_section(".text", b"\x90\x91\x92\x93\x94\x95\x96\x97")]
  let res = resolution(unit_sections)
  let layout = arrange.arrange(res, request.Amd64, LIMITS, request.Static, false, segments.Options(binary: true))?
  let mapped = mapfile.lines(res, layout, true, binary: true)?
  let text = mapped.join("\n")
  assert text.find("EHDR") == null
  assert text.find("PHDR") == null
  assert text.find("SHDR") == null
  assert text.find(".shstrtab") == null
  assert text.find(".text") != null
}

test rwx_detection_ignores_empty_segments {
  let made = [plan.Segment(kind: abi.PT_LOAD, flags: RWE, offset: 0, address: 0, file_size: 0, memory_size: 0, align: 4096)]
  assert !segments.has_rwx(made)
  let real = [plan.Segment(kind: abi.PT_LOAD, flags: RWE, offset: 0, address: 0, file_size: 8, memory_size: 8, align: 4096)]
  assert segments.has_rwx(real)
}

test relro_can_be_disabled_and_openbsd_random_data_has_its_segments {
  let sections = [section(".text", abi.SHT_PROGBITS, TEXT, 16, 8), section(".data.rel.ro", abi.SHT_PROGBITS, DATA, 8, 8), section(".openbsd.randomdata", abi.SHT_PROGBITS, DATA, 8, 8)]
  let enabled = laid_out(sections, request.Amd64, segments.Options(), request.StaticPie)
  let relro = (enabled.segments |> where .kind == abi.PT_GNU_RELRO)[0]
  assert relro.file_size <= relro.memory_size
  assert (relro.address + relro.memory_size) % 4096 == 0
  let openbsd = (enabled.segments |> where .kind == abi.PT_OPENBSD_RANDOMIZE)[0]
  assert openbsd.address == chunk(enabled, ".openbsd.randomdata").address
  assert openbsd.flags == RW
  let off = laid_out(sections, request.Amd64, segments.Options(relro: false), request.StaticPie)
  assert !(off.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
  # A static Executable gets the same RELRO region as the position-independent kinds, and the same opt-outs.
  let plain = laid_out(sections, request.Amd64, segments.Options(), request.Static)
  let plain_relro = (plain.segments |> where .kind == abi.PT_GNU_RELRO)[0]
  assert plain_relro.address == chunk(plain, ".data.rel.ro").address
  assert (plain_relro.address + plain_relro.memory_size) % 4096 == 0
  let off_static = laid_out(sections, request.Amd64, segments.Options(relro: false), request.Static)
  assert !(off_static.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
  let packed_static = laid_out(sections, request.Amd64, segments.Options(nmagic: true), request.Static)
  assert !(packed_static.segments |> any { |segment| segment.kind == abi.PT_GNU_RELRO })
}

test keep_text_section_prefix_splits_hot_unknown_and_unlikely {
  let sections = [section(".text", abi.SHT_PROGBITS, TEXT, 16, 4), section(".text.hot.a", abi.SHT_PROGBITS, TEXT, 16, 4), section(".text.unknown.b", abi.SHT_PROGBITS, TEXT, 16, 4), section(".text.unlikely.c", abi.SHT_PROGBITS, TEXT, 16, 4)]
  let plain = laid_out(sections, request.Amd64, segments.Options())
  assert [found.name for found in plain.chunks] == [".text"]
  let kept = laid_out(sections, request.Amd64, segments.Options(), request.Static, placement.Settings(keep_text_section_prefix: true))
  assert [found.name for found in kept.chunks] == [".text", ".text.hot", ".text.unknown", ".text.unlikely"]
}

test relro_zero_filled_sections_extend_the_segment_without_file_bytes {
  let sections = [section(".text", abi.SHT_PROGBITS, TEXT, 16, 8), section(".data.rel.ro", abi.SHT_PROGBITS, DATA, 8, 8), section(".copyrel.rel.ro", abi.SHT_NOBITS, DATA, 16, 128), section(".bss", abi.SHT_NOBITS, DATA, 8, 64)]
  let layout = laid_out(sections, request.Amd64, segments.Options(), request.StaticPie)
  let relro = (layout.segments |> where .kind == abi.PT_GNU_RELRO)[0]
  let copyrel = chunk(layout, ".copyrel.rel.ro")
  let bss = chunk(layout, ".bss")
  assert copyrel.address >= relro.address and copyrel.address + copyrel.size <= relro.address + relro.memory_size
  assert bss.address >= relro.address + relro.memory_size
  assert relro.file_size < relro.memory_size
}

test a_writable_section_after_zero_filled_relro_starts_a_load_after_the_relro_page {
  let sections = [section(".rodata", abi.SHT_PROGBITS, READONLY, 1, 16), section(".text", abi.SHT_PROGBITS, TEXT, 16, 8), section(".data.rel.ro", abi.SHT_PROGBITS, DATA, 8, 8), section(".copyrel.rel.ro", abi.SHT_NOBITS, DATA, 16, 128), section(".data", abi.SHT_PROGBITS, DATA, 8, 24), section(".bss", abi.SHT_NOBITS, DATA, 8, 64)]
  let layout = laid_out(sections, request.Amd64, segments.Options(), request.Exec)
  let relro = (layout.segments |> where .kind == abi.PT_GNU_RELRO)[0]
  let relro_end = relro.address + relro.memory_size
  let data = chunk(layout, ".data")
  let bss = chunk(layout, ".bss")
  let carried = [segment for segment in loads(layout) if segment.address <= relro.address and relro_end <= segment.address + segment.memory_size]
  assert carried.len() == 1
  # The relro region is padded to the page end and the next chunk resumes from there plus the place its
  # predecessor ended at in the page, so the file offset keeps its page position without a zero gap.
  let copyrel = chunk(layout, ".copyrel.rel.ro")
  let closed = copyrel.address + copyrel.size
  assert data.address == arrange.align_up(arrange.align_up(closed, 4096) + closed % 4096, data.align)
  assert data.address >= relro_end and data.address < relro_end + 4096
  assert data.offset % 4096 == data.address % 4096
  let home = [segment for segment in loads(layout) if segment.address == data.address]
  assert home.len() == 1
  assert home[0].address >= relro_end
  assert bss.address >= data.address + data.size and bss.address < home[0].address + home[0].memory_size
}

test file_sections_after_a_zero_filled_relro_section_keep_their_address_mapping {
  let sections = [section(".rodata", abi.SHT_PROGBITS, READONLY, 1, 16), section(".text", abi.SHT_PROGBITS, TEXT, 16, 8), section(".data.rel.ro", abi.SHT_PROGBITS, DATA, 8, 8), section(".copyrel.rel.ro", abi.SHT_NOBITS, DATA, 16, 128), section(".data", abi.SHT_PROGBITS, DATA, 8, 24), section(".bss", abi.SHT_NOBITS, DATA, 8, 64)]
  for kind in [request.StaticPie, request.Exec] {
    let layout = laid_out(sections, request.Amd64, segments.Options(), kind)
    let data = chunk(layout, ".data")
    assert data.offset > 0
    for segment in loads(layout) {
      for found in layout.chunks {
        if found.kind == abi.SHT_NOBITS or found.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
        if found.address < segment.address or found.address + found.size > segment.address + segment.file_size { continue }
        assert found.offset - segment.offset == found.address - segment.address, f"{found.name} at {found.address} is at file offset {found.offset} in segment {segment.address}"
      }
    }
  }
}
