use src.contracts.abi
use src.contracts.linker
use src.contracts.object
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

pure dynamic_symbol(name: Str, kind: Int, value: Int = 0, size: Int = 0, align: Int = 1, visibility: Int = 0) -> elfshared.Symbol {
  elfshared.Symbol(
    name: name, version: "", default_version: false, hidden: false, value: value, size: size,
    kind: kind, bind: 1, visibility: visibility, undefined: false, align: align, writable: true,
  )
}

pure library_of(machine: request.Machine, symbols: List[elfshared.Symbol]) -> List[inputs.DynamicInput] {
  let library = elfshared.Library(name: "libc.so", soname: "libc.so", needed: [], machine: machine, symbols: symbols)
  [inputs.DynamicInput(path: "libc.so", library: library)]
}

pure libc_like(machine: request.Machine, name: Str = "puts", kind: Int = 2) -> List[inputs.DynamicInput] {
  library_of(machine, [dynamic_symbol(name, kind)])
}

pure pie_request() -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), output_kind: request.Pie)
}

pure exec_request() -> request.Request {
  request.Request(inputs: [], limits: request.Limits(), output_kind: request.Exec)
}

pure section_named(parts: List[linker.Part], name: Str) -> linker.Part? {
  for part in parts {
    for section in part.sections {
      if section.name == name { return part }
    }
  }
  null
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

test an_exec_copy_relocation_allocates_copyrel_and_aliases {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "value", 1)
  let library = library_of(machine, [dynamic_symbol("value", 1, value: 16, size: 4, align: 8), dynamic_symbol("alias", 1, value: 16, size: 4, align: 8)])
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library, {})?
  let copies = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".copyrel"]
  assert copies.len() == 1
  let copy = copies[0]
  assert copy.sections[0].kind == abi.SHT_NOBITS
  assert copy.sections[0].align == 8
  assert copy.sections[0].size == 4
  assert [symbol.name for symbol in copy.symbols if symbol.bind != abi.STB_LOCAL] == ["value", "alias"]
  assert section_named(built, ".rela.dyn") != null
}

test an_exec_copy_relocation_refuses_protected_symbols_and_nocopyreloc {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "value", 1)
  let protected = library_of(machine, [dynamic_symbol("value", 1, size: 4, visibility: 3)])
  match dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), protected, {}) {
    Err(error) => assert "protected symbol" in error.message
    Ok(_) => assert false, "accepted"
  }
  let refused = {...exec_request(), z_copyreloc: false}
  match dynamicout.parts([object], base_object(machine), {}, machine, refused, libc_like(machine, "value", 1), {}) {
    Err(error) => assert "recompile with -fPIC" in error.message
    Ok(_) => assert false, "accepted"
  }
}

test an_exec_address_of_an_imported_function_creates_a_plt_entry {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "fn", 2)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), libc_like(machine, "fn", 2), {})?
  assert section_named(built, ".copyrel") == null
  let plts = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".plt"]
  assert plts.len() == 1
  let plt = plts[0]
  assert "fn$plt" in [symbol.name for symbol in plt.symbols]
  assert "fn" in [symbol.name for symbol in plt.symbols]
  assert section_named(built, ".dynsym") != null
}
