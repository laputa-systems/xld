use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.layout.tls

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int) -> object.Section {
  let data = if kind == abi.SHT_NOBITS { b"" } else { bytes.zero(size) ?? b"" }
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

const LOADED = 2
const WRITABLE = 3
const THREAD_LOCAL = 1027

pure null_section() -> object.Section {
  section("", abi.SHT_NULL, 0, 1, 0)
}

pure resolution(sections: List[object.Section]) -> plan.Resolution {
  let unit = object.Object(name: "t.o",  machine: request.Amd64,  sections: [null_section()] + sections,  symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[] for _ in range(sections.len() + 1)]))
  plan.Resolution(objects: [unit], sites: {})
}

pure laid_out(sections: List[object.Section]) -> plan.Layout {
  match arrange.arrange(resolution(sections), request.Amd64, request.Limits()) {
    Ok(layout) => layout
    Err(problem) => {
      assert false, problem.message
      plan.Layout(chunks: [], segments: [], addresses: [], file_size: 0)
    }
  }
}

pure chunk(layout: plan.Layout, name: Str) -> plan.Chunk {
  let found = [candidate for candidate in layout.chunks if candidate.name == name]
  assert found.len() == 1, f"{name} is {found.len()} chunks"
  found[0]
}

pure tls_segment(layout: plan.Layout) -> plan.Segment {
  let found = [candidate for candidate in layout.segments if candidate.kind == abi.PT_TLS]
  assert found.len() == 1, "the layout has no single PT_TLS segment"
  found[0]
}

test the_template_has_the_initialized_data_and_then_the_zeroed_tail {
  let layout = laid_out([
    section(".text", abi.SHT_PROGBITS, 6, 16, 32),
    section(".data", abi.SHT_PROGBITS, WRITABLE, 8, 8),
    section(".tbss", abi.SHT_NOBITS, THREAD_LOCAL, 16, 20),
    section(".tdata", abi.SHT_PROGBITS, THREAD_LOCAL, 8, 12),
    section(".bss", abi.SHT_NOBITS, WRITABLE, 8, 8),
  ])
  let data = chunk(layout, ".tdata")
  let zeroes = chunk(layout, ".tbss")
  assert [candidate.name for candidate in layout.chunks] == [".text", ".tdata", ".tbss", ".relro_padding", ".data", ".bss"]
  assert data.flags == THREAD_LOCAL
  assert data.address % 16 == 0
  assert zeroes.address == arrange.align_up(data.address + 12, 16)
  let segment = tls_segment(layout)
  assert segment.address == data.address
  assert segment.offset == data.offset
  assert segment.file_size == 12
  assert segment.memory_size == zeroes.address + 20 - data.address
  assert segment.align == 16
  assert segment.flags == abi.PF_R
}

test zeroed_thread_data_takes_no_address_space_and_no_file_space {
  let layout = laid_out([
    section(".tdata", abi.SHT_PROGBITS, THREAD_LOCAL, 8, 12),
    section(".tbss", abi.SHT_NOBITS, THREAD_LOCAL, 8, 4096),
    section(".data", abi.SHT_PROGBITS, WRITABLE, 8, 8),
  ])
  let data = chunk(layout, ".tdata")
  let zeroes = chunk(layout, ".tbss")
  let pad = chunk(layout, ".relro_padding")
  let following = chunk(layout, ".data")
  # The thread template takes no address space, so the zeroed tail keeps the address right after .tdata and the RELRO
  # padding covers it and the rest of the page; .data starts on the next page at the same offset within it.
  assert zeroes.address == arrange.align_up(data.address + 12, 8)
  assert pad.address == data.address + 12
  assert pad.size == arrange.align_up(pad.address, 4096) - pad.address
  assert following.address == arrange.align_up(pad.address + pad.size + pad.address % 4096, 8)
  assert layout.file_size == following.offset + following.size
  let loaded = [segment for segment in layout.segments if segment.kind == abi.PT_LOAD and segment.flags == abi.PF_R + abi.PF_W]
  assert loaded.len() == 2
  assert loaded[0].memory_size < 8192
  assert loaded[1].memory_size == following.size
}

test distinct_zeroed_thread_sections_do_not_share_an_address {
  let layout = laid_out([
    section(".tbss", abi.SHT_NOBITS, THREAD_LOCAL, 1, 1024),
    section(".tcommon", abi.SHT_NOBITS, THREAD_LOCAL, 1, 1024),
    section(".data", abi.SHT_PROGBITS, WRITABLE, 8, 8),
  ])
  let zeroes = chunk(layout, ".tbss")
  let common = chunk(layout, ".tcommon")
  assert common.address == zeroes.address + 1024
  assert tls_segment(layout).memory_size == 2048
  assert chunk(layout, ".data").address == arrange.align_up(zeroes.address, 8)
}

test the_template_is_aligned_for_its_most_aligned_section {
  let layout = laid_out([
    section(".tdata", abi.SHT_PROGBITS, THREAD_LOCAL, 4, 4),
    section(".tbss", abi.SHT_NOBITS, THREAD_LOCAL, 64, 4),
  ])
  let segment = tls_segment(layout)
  assert segment.align == 64
  assert segment.address % 64 == 0
  assert segment.address % 64 == segment.offset % 64
  assert chunk(layout, ".tbss").address % 64 == 0
}

test only_zeroed_thread_data_has_a_template_with_no_file_contents {
  let layout = laid_out([section(".tbss", abi.SHT_NOBITS, THREAD_LOCAL, 8, 24)])
  let segment = tls_segment(layout)
  assert segment.file_size == 0
  assert segment.memory_size == 24
  assert segment.address == chunk(layout, ".tbss").address
}

test sections_named_after_the_function_or_variable_join_one_chunk {
  let layout = laid_out([
    section(".tdata.a", abi.SHT_PROGBITS, THREAD_LOCAL, 4, 4),
    section(".tdata.b", abi.SHT_PROGBITS, THREAD_LOCAL, 8, 8),
    section(".tbss.c", abi.SHT_NOBITS, THREAD_LOCAL, 4, 4),
  ])
  assert chunk(layout, ".tdata").size == 16
  assert chunk(layout, ".tbss").size == 4
  assert [candidate.name for candidate in layout.chunks] == [".tdata", ".tbss", ".relro_padding"]
}

test an_output_without_thread_data_has_no_template {
  let layout = laid_out([section(".data", abi.SHT_PROGBITS, WRITABLE, 8, 8), section(".bss", abi.SHT_NOBITS, WRITABLE, 8, 8)])
  assert tls.segment(layout) == null
}

test header_space_for_the_template_is_reserved {
  let layout = laid_out([section(".tdata", abi.SHT_PROGBITS, THREAD_LOCAL, 8, 8)])
  let head = (layout.segments |> where .kind == abi.PT_LOAD)[0]
  assert head.memory_size == 64 + 56 * layout.segments.len()
}

test the_thread_pointer_is_past_the_block_on_amd64_and_before_it_on_arm64 {
  let segment = plan.Segment(kind: abi.PT_TLS, flags: abi.PF_R, offset: 0, address: 4096, file_size: 12, memory_size: 40, align: 16)
  assert tls.thread_pointer(request.Amd64, segment) == 4144
  assert tls.thread_pointer(request.Arm64, segment) == 4080
  assert tls.block_start(segment) == 4096
  let wide = {...segment, align: 64, address: 4160}
  assert tls.thread_pointer(request.Amd64, wide) == 4224
  assert tls.thread_pointer(request.Arm64, wide) == 4096
  assert wide.address - tls.thread_pointer(request.Arm64, wide) == 64
}
