use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.dynamicout

const SHF_ALLOC = 2
const SHF_EXECINSTR = 4
const R_X86_64_PC32 = 2
const R_X86_64_PLT32 = 4
const R_X86_64_32S = 11
const R_AARCH64_TLSDESC_CALL = 569

pure section(name: Str, kind: Int, flags: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 4, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure base_object(machine: request.Machine) -> object.Object {
  object.Object(
    name: "<linker>", machine: machine,
    sections: [section("", abi.SHT_NULL, 0, 0, b"")],
    symbols: [], first_global: 0, relocations: [[]],
  )
}

pure call_object(machine: request.Machine, kind: Int, symbol_name: Str = "puts", symbol_kind: Int = 0) -> object.Object {
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let symbols = [
    object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
    object.Symbol(name: symbol_name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: symbol_kind, visibility: 0, place: object.Undefined),
  ]
  object.Object(
    name: "a.o", machine: machine,
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code],
    symbols: symbols, first_global: 0,
    relocations: [[], [object.Relocation(offset: 0, kind: kind, symbol: 1, addend: 0)]],
  )
}

pure libc_like(machine: request.Machine, name: Str = "puts", kind: Int = 2) -> List[inputs.DynamicInput] {
  let symbol = elfshared.Symbol(
    name: name, version: "", default_version: false, hidden: false, value: 0, size: 0,
    kind: kind, bind: 1, visibility: 0, undefined: false, align: 1, writable: false,
  )
  let library = elfshared.Library(name: "libc.so", soname: "libc.so", needed: [], machine: machine, symbols: [symbol])
  [inputs.DynamicInput(path: "libc.so", library: library)]
}

pure pie_request() -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), output_kind: request.Pie)
}

test a_call_through_the_plt_is_accepted {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PLT32)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine), {})?
  let names = [part.sections[0].name for part in built if !part.sections.is_empty()]
  assert ".plt" in names
  assert ".got.plt" in names
  assert ".rela.plt" in names
  assert ".rela.dyn" not in names
}

test an_absolute_reference_to_an_imported_symbol_needs_a_copy_relocation {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32)
  let result = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine), {})
  assert result is Err(_)
  match result {
    Err(error) => assert "copy relocation" in error.message
    Ok(_) => ()
  }
}

test a_narrow_absolute_relocation_is_refused {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_32S)
  let result = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine), {})
  assert result is Err(_)
  match result {
    Err(error) => assert "R_X86_64_32S" in error.message
    Ok(_) => ()
  }
}

test a_marker_only_relocation_against_an_imported_tls_symbol_is_accepted {
  let machine = request.Arm64
  let object = call_object(machine, R_AARCH64_TLSDESC_CALL, "x", 6)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine, "x", 6), {})?
  assert built.len() > 0
}

pure absolute_object(machine: request.Machine, symbol: object.Symbol) -> object.Object {
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 8, b"\0\0\0\0\0\0\0\0")
  object.Object(
    name: "t.o", machine: machine,
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code],
    symbols: [symbol], first_global: 0,
    relocations: [[], [object.Relocation(offset: 0, kind: 1, symbol: 0, addend: 0)]],
  )
}

test an_absolute_address_in_a_read_only_section_sets_textrel {
  let machine = request.Amd64
  let local = object.Symbol(name: "target", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))
  let object = absolute_object(machine, local)
  let sites: Map[plan.Site] = {target: plan.Site(object: 0, symbol: 0)}
  let built = dynamicout.parts([object], base_object(machine), sites, machine, pie_request(), [], {})?
  let names = [part.sections[0].name for part in built if !part.sections.is_empty()]
  assert ".rela.dyn" in names
  let refused = dynamicout.parts([object], base_object(machine), sites, machine, {...pie_request(), z_text: true}, [], {})
  match refused {
    Err(failure.LinkError.Report {lines, ..}) => assert "recompile with -fPIC" in lines[0]
    else => assert false
  }
  let lines = dynamicout.textrel_warnings([object], machine, request.Pie)
  assert lines.len() == 1
  assert "relocation against symbol `target' in read-only section" in lines[0]
}

test an_absolute_reference_to_an_imported_symbol_can_be_a_text_relocation {
  let machine = request.Amd64
  let imported = object.Symbol(name: "puts", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let object = absolute_object(machine, imported)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine), {})?
  let names = [part.sections[0].name for part in built if !part.sections.is_empty()]
  assert ".rela.dyn" in names
  let lines = dynamicout.textrel_warnings([object], machine, request.Pie)
  assert lines.len() == 1
  assert "relocation against symbol `puts' in read-only section" in lines[0]

}

const R_X86_64_64 = 1
const SHF_WRITE = 1
const SHT_ANDROID_RELA = 1610612738

pure pointer_object(machine: request.Machine, kind: Int, offsets: List[Int], align: Int) -> object.Object {
  let null_section = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let data = object.Section(name: ".data", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC + SHF_WRITE, align: align, entry_size: 0, size: 16, link: 0, info: 0, data: bytes.zero(16)?)
  let local = object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InSection(1))
  let start = object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))
  let entries = [object.Relocation(offset: offset, kind: kind, symbol: 0, addend: 0) for offset in offsets]
  object.Object(name: "ptr.o", machine: machine, sections: [null_section, data], symbols: [local, start], first_global: 1, relocations: [[], entries])
}

pure packed_request(pack: request.PackRelocs) -> request.Request {
  let base = pie_request()
  {...base, pack_dyn_relocs: pack}
}

pure section_named(parts: List[linker.Part], name: Str) -> object.Section {
  for part in parts {
    for section in part.sections {
      if section.name == name { return section }
    }
  }
  object.Section(name: "<missing>", kind: 0, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
}

pure part_named(parts: List[linker.Part], name: Str) -> linker.Part {
  for part in parts {
    for section in part.sections {
      if section.name == name { return part }
    }
  }
  linker.Part(sections: [], symbols: [], relocations: [])
}

test relr_packs_aligned_relative_relocations_and_leaves_rela_dyn_out {
  let machine = request.Amd64
  let object = pointer_object(machine, R_X86_64_64, [0, 8], 8)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, packed_request(request.PackRelr), [], {})?
  assert section_named(built, ".relr.dyn").name == ".relr.dyn"
  assert section_named(built, ".relr.dyn").size == 16
  assert section_named(built, ".relr.dyn").data.slice(8) == bytes.from_ints([3, 0, 0, 0, 0, 0, 0, 0])?
  assert section_named(built, ".rela.dyn").name == "<missing>"
  let relr = part_named(built, ".relr.dyn")
  assert relr.relocations[0].len() == 1
  assert relr.relocations[0][0].offset == 0
  assert relr.relocations[0][0].addend == 0
}

test relr_leaves_an_unaligned_relative_relocation_in_rela_dyn {
  let machine = request.Amd64
  let object = pointer_object(machine, R_X86_64_64, [4], 8)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, packed_request(request.PackRelr), [], {})?
  assert section_named(built, ".relr.dyn").name == ".relr.dyn"
  assert section_named(built, ".relr.dyn").size == 0
  assert section_named(built, ".rela.dyn").name == ".rela.dyn"
  assert section_named(built, ".rela.dyn").size == 24
}

test android_packs_all_dynamic_relocations_as_aps2 {
  let machine = request.Amd64
  let object = pointer_object(machine, R_X86_64_64, [0, 8], 8)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, packed_request(request.PackAndroid), [], {})?
  let rela = section_named(built, ".rela.dyn")
  assert rela.kind == SHT_ANDROID_RELA
  assert rela.align == 1
  assert rela.entry_size == 0
  assert rela.data.slice(0, length: 4) == b"APS2"
  assert section_named(built, ".relr.dyn").name == "<missing>"
}

test android_with_relr_splits_relative_relocations_into_relr {
  let machine = request.Amd64
  let object = pointer_object(machine, R_X86_64_64, [0, 8], 8)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, packed_request(request.PackAndroidRelr), [], {})?
  assert section_named(built, ".rela.dyn").kind == SHT_ANDROID_RELA
  assert section_named(built, ".relr.dyn").size == 16
  assert section_named(built, ".relr.dyn").kind == 19
}
