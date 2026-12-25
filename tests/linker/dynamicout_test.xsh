use src.contracts.abi
use src.contracts.failure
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
