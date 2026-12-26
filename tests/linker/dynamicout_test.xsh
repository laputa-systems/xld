use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.shared as elfshared
use src.io.inputs
use src.linker.dynamicout
use src.linker.versioning

const SHF_ALLOC = 2
const SHF_EXECINSTR = 4
const R_X86_64_PC32 = 2
const R_X86_64_PLT32 = 4
const R_X86_64_32S = 11
const R_X86_64_GOTOFF64 = 25
const R_AARCH64_TLSDESC_CALL = 569

pure section(name: Str, kind: Int, flags: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 4, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure base_object(machine: request.Machine) -> object.Object {
  object.Object(
    name: "<linker>",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b"")], 
    symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[]]), 
  )
}

pure call_object(machine: request.Machine, kind: Int, symbol_name: Str = "puts", symbol_kind: Int = 0) -> object.Object {
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let symbols = [
    object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
    object.Symbol(name: symbol_name, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: symbol_kind, visibility: 0, place: object.Undefined),
  ]
  object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols(symbols),  first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: kind, symbol: 1, addend: 0)]]), 
  )
}

pure dynamic_symbol(name: Str, kind: Int, value: Int = 0, size: Int = 0, align: Int = 1, visibility: Int = 0, readonly: Bool = false) -> elfshared.Symbol {
  elfshared.Symbol(
    name: name, version: "", default_version: false, hidden: false, value: value, size: size,
    kind: kind, bind: 1, visibility: visibility, undefined: false, align: align, writable: true, readonly: readonly,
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

pure part_holding(parts: List[linker.Part], name: Str) -> linker.Part? {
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

test a_pc_relative_reference_to_imported_data_creates_a_copy_relocation_in_a_pie {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "value", 1)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine, "value", 1), {})?
  let copies = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".copyrel"]
  assert copies.len() == 1
  assert part_holding(built, ".rela.dyn") != null
}

test a_got_off_reference_to_imported_data_creates_a_copy_relocation_in_a_pie {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_GOTOFF64, "value", 1)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine, "value", 1), {})?
  let copies = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".copyrel"]
  assert copies.len() == 1
}

test a_got_off_reference_to_imported_function_creates_a_canonical_plt_in_a_pie {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_GOTOFF64, "fn", 2)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine, "fn", 2), {})?
  assert part_holding(built, ".copyrel") == null
  let plts = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".plt"]
  assert plts.len() == 1
  assert "fn" in [symbol.name for symbol in plts[0].symbols]
}

test a_got_off_reference_to_a_preemptible_shared_definition_is_refused {
  let machine = request.Amd64
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let data = section(".data", abi.SHT_PROGBITS, SHF_ALLOC + 1, 4, b"\0\0\0\0")
  let unit = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code, data], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "foo", value: 0, size: 4, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.InSection(2)),
      object.Symbol(name: "get", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_GOTOFF64, symbol: 0, addend: 0)], []]), 
  )
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 0)
  let shared = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Shared)
  match dynamicout.parts([unit], base_object(machine), sites, machine, shared, [], {}) {
    Err(error) => assert "preemptible symbol `foo'" in error.message, error.message
    Ok(_) => assert false, "accepted"
  }
}

test a_dynamic_undefined_weak_reference_that_needs_a_copy_relocation_is_refused {
  let machine = request.Amd64
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let unit = object.Object(
    name: "b.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
      object.Symbol(name: "foo", value: 0, size: 0, bind: abi.STB_WEAK, kind: 1, visibility: 0, place: object.Undefined),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_32S, symbol: 1, addend: 0)]]), 
  )
  let wanted = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Exec, z_dynamic_undefined_weak: true)
  match dynamicout.parts([unit], base_object(machine), {}, machine, wanted, [], {}) {
    Err(error) => assert "cannot create a copy relocation for foo" in error.message, error.message
    Ok(_) => assert false, "accepted"
  }
}

test a_pc_relative_reference_to_an_imported_function_creates_a_canonical_plt_in_a_pie {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "fn", 2)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine, "fn", 2), {})?
  assert part_holding(built, ".copyrel") == null
  let plts = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".plt"]
  assert plts.len() == 1
  assert "fn" in [symbol.name for symbol in plts[0].symbols]
}

test a_pc_relative_reference_to_an_absolute_symbol_is_refused_when_position_independent {
  let machine = request.Amd64
  let defining = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b"")], 
    symbols: object.columns_of_symbols([object.Symbol(name: "foo", value: 3, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Absolute)]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[]]), 
  )
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let referring = object.Object(
    name: "b.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([object.Symbol(name: "foo", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_PC32, symbol: 0, addend: 0)]]), 
  )
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 0)
  let shared = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Shared)
  let refused = dynamicout.parts([defining, referring], base_object(machine), sites, machine, pie_request(), [], {})
  assert refused is Err(_)
  match refused {
    Err(error) => assert "recompile with -fPIC" in error.message, error.message
    Ok(_) => ()
  }
  let refused_shared = dynamicout.parts([defining, referring], base_object(machine), sites, machine, shared, [], {})
  assert refused_shared is Err(_)
  match refused_shared {
    Err(error) => assert "recompile with -fPIC" in error.message, error.message
    Ok(_) => ()
  }
  let allowed = dynamicout.parts([defining, referring], base_object(machine), sites, machine, exec_request(), [], {})?
  assert allowed.len() > 0
  let weak = object.Object(
    name: "c.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([object.Symbol(name: "_DYNAMIC", value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_PC32, symbol: 0, addend: 0)]]), 
  )
  let linked = dynamicout.parts([weak], base_object(machine), {}, machine, pie_request(), [], {})?
  assert linked.len() > 0
}

test a_pc_relative_reference_to_a_linker_definition_is_accepted_in_a_pie {
  let machine = request.Amd64
  let unit = call_object(machine, R_X86_64_PC32, "__ehdr_start", 0)
  let edge = object.Symbol(name: "__ehdr_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 2, place: object.ImageStart)
  let built = dynamicout.parts([unit], base_object(machine), {}, machine, pie_request(), [], {}, null, [edge])?
  assert built.len() > 0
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

test a_narrow_absolute_relocation_is_accepted_in_a_position_dependent_output {
  let machine = request.Amd64
  let unit = call_object(machine, R_X86_64_32S, "value", 1)
  let plain = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Static)
  let built = dynamicout.parts([unit], base_object(machine), {}, machine, plain, libc_like(machine, "value", 1), {})?
  assert built.len() > 0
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
    name: "t.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([symbol]),  first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: 1, symbol: 0, addend: 0)]]), 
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

pure weak_call_object(machine: request.Machine, kind: Int, symbol_name: Str) -> object.Object {
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let symbols = [
    object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
    object.Symbol(name: symbol_name, value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined),
  ]
  object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols(symbols),  first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: kind, symbol: 1, addend: 0)]]), 
  )
}

test a_weak_reference_keeps_a_library_import_weak {
  let machine = request.Amd64
  let object = weak_call_object(machine, R_X86_64_PLT32, "puts")
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), libc_like(machine), {})?
  var dynsym: Bytes = b""
  for part in built {
    for item in part.sections {
      if item.name == ".dynsym" { dynsym = item.data }
    }
  }
  assert dynsym.len() == 2 * 24
  assert (dynsym.byte_at(24 + 4) ?? 0) / 16 == abi.STB_WEAK
}


test a_hidden_weak_undefined_reference_is_not_a_dynamic_symbol {
  let machine = request.Amd64
  let visible = weak_call_object(machine, R_X86_64_PLT32, "foo")
  assert "foo" in dynamicout.external_names([visible], [], request.Shared)
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let hidden = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1)),
      object.Symbol(name: "foo", value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 2, place: object.Undefined),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_PLT32, symbol: 1, addend: 0)]]), 
  )
  assert !("foo" in dynamicout.external_names([hidden], [], request.Shared))
  let shared = request.Request(inputs: [], limits: request.Limits(), output_kind: request.Shared)
  let built = dynamicout.parts([hidden], base_object(machine), {}, machine, shared, [], {})?
  let dynstr = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".dynstr"][0].sections[0].data
  assert dynstr.find(b"foo") == null
}

test dynamic_section_declares_init_and_fini_arrays {
  let machine = request.Amd64
  let array = section(".init_array", abi.SHT_INIT_ARRAY, SHF_ALLOC + 1, 8, bytes.zero(8)?)
  let object = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), array], 
    symbols: object.columns_of_symbols([]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let built = dynamicout.parts([object], base_object(machine), {}, machine, pie_request(), [], {})?
  var data = b""
  for part in built {
    for item in part.sections {
      if item.name == ".dynamic" { data = item.data }
    }
  }
  var tags: List[Int] = []
  for index in range(data.len() / 16) {
    tags += [bytes.unpack_le(data, width: 8, offset: index * 16) ?? -1]
  }
  assert 25 in tags and 27 in tags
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
  assert part_holding(built, ".rela.dyn") != null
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
  assert part_holding(built, ".copyrel") == null
  let plts = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".plt"]
  assert plts.len() == 1
  let plt = plts[0]
  assert "fn$plt" in [symbol.name for symbol in plt.symbols]
  assert "fn" in [symbol.name for symbol in plt.symbols]
  assert part_holding(built, ".dynsym") != null
}

test an_exec_copyrel_export_carries_the_library_version_binding {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "value", 1)
  let versioned = elfshared.Symbol(
    name: "value", version: "V1", version_index: 2, default_version: true, hidden: false,
    value: 0, size: 4, kind: 1, bind: 1, visibility: 0, undefined: false, align: 1, writable: true,
  )
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library_of(machine, [versioned]), {})?
  assert part_holding(built, ".gnu.version") != null
  assert part_holding(built, ".gnu.version_r") != null
  assert part_holding(built, ".gnu.version_d") == null
}

test an_exec_exports_a_definition_the_version_assignment_marks {
  let machine = request.Amd64
  let data = section(".data", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 4, b"\0\0\0\0")
  let object = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), data], 
    symbols: object.columns_of_symbols([object.Symbol(name: "published", value: 0, size: 4, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.InSection(1))]), 
    first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  var sites: Map[plan.Site] = {}
  sites["published"] = plan.Site(object: 0, symbol: 0)
  let applied = versioning.Applied(definitions: [], exported: {published: true}, version: {}, hidden: {}, localized: {}, listed: {}, warnings: [])
  let exported = dynamicout.parts([object], base_object(machine), sites, machine, exec_request(), [], {}, applied, [])?
  let hidden = dynamicout.parts([object], base_object(machine), sites, machine, exec_request(), [], {}, null, [])?
  let dynsym_exp = [part for part in exported if !part.sections.is_empty() and part.sections[0].name == ".dynsym"][0]
  let dynsym_hidden = [part for part in hidden if !part.sections.is_empty() and part.sections[0].name == ".dynsym"][0]
  assert dynsym_exp.sections[0].size == 48
  assert dynsym_hidden.sections[0].size == 24
  let dynstr = [part for part in exported if !part.sections.is_empty() and part.sections[0].name == ".dynstr"][0]
  assert dynstr.sections[0].data.find(b"published") != null
}

test an_exec_versioned_reference_resolves_to_the_library_default_version {
  let machine = request.Amd64
  let versioned = elfshared.Symbol(
    name: "value", version: "V1", version_index: 2, default_version: true, hidden: false,
    value: 0, size: 4, kind: 1, bind: 1, visibility: 0, undefined: false, align: 1, writable: true,
  )
  let object = call_object(machine, R_X86_64_PC32, "value@V1", 1)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library_of(machine, [versioned]), {})?
  let copies = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".copyrel"]
  assert copies.len() == 1
  assert [symbol.name for symbol in copies[0].symbols if symbol.bind != abi.STB_LOCAL] == ["value@V1"]
  let dynstr = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".dynstr"][0].sections[0].data
  assert dynstr.find(b"value") != null
  assert dynstr.find(b"value@V1") == null
  assert part_holding(built, ".gnu.version") != null
  assert part_holding(built, ".gnu.version_r") != null
}

test an_exec_plain_and_versioned_references_share_one_copyrel {
  let machine = request.Amd64
  let versioned = elfshared.Symbol(
    name: "value", version: "V1", version_index: 2, default_version: true, hidden: false,
    value: 0, size: 4, kind: 1, bind: 1, visibility: 0, undefined: false, align: 1, writable: true,
  )
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 16, bytes.zero(16)?)
  let object = object.Object(
    name: "a.o",  machine: machine, 
    sections: [section("", abi.SHT_NULL, 0, 0, b""), code], 
    symbols: object.columns_of_symbols([
      object.Symbol(name: "value", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.Undefined),
      object.Symbol(name: "value@V1", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 1, visibility: 0, place: object.Undefined),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_PC32, symbol: 0, addend: 0), object.Relocation(offset: 8, kind: R_X86_64_PC32, symbol: 1, addend: 0)]]), 
  )
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library_of(machine, [versioned]), {})?
  let copies = [part for part in built if !part.sections.is_empty() and part.sections[0].name == ".copyrel"]
  assert copies.len() == 1
  assert copies[0].sections[0].size == 4
  let names = [symbol.name for symbol in copies[0].symbols if symbol.bind != abi.STB_LOCAL]
  assert names == ["value@V1", "value"]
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
  object.Object(name: "ptr.o",  machine: machine,  sections: [null_section, data],  symbols: object.columns_of_symbols([local, start]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], entries]))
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

pure executable_object(machine: request.Machine) -> object.Object {
  let code = section(".text", abi.SHT_PROGBITS, SHF_ALLOC + SHF_EXECINSTR, 4, b"\0\0\0\0")
  let symbols = [object.Symbol(name: "_start", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))]
  object.Object(name: "a.o",  machine: machine,  sections: [section("", abi.SHT_NULL, 0, 0, b""), code],  symbols: object.columns_of_symbols(symbols),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], []]))
}

const CIE = b"\x14\0\0\0\0\0\0\0\x01zR\0\x01\x78\x10\x01\x1b\x0c\x07\x08\x90\x01\0\0"

pure eh_frame_base(machine: request.Machine) -> object.Object {
  let frame = section(".eh_frame", abi.SHT_PROGBITS, SHF_ALLOC, CIE.len(), CIE)
  let symbols = [object.Symbol(name: "__gxx_personality_v0", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.Undefined)]
  object.Object(name: "<linker>",  machine: machine,  sections: [section("", abi.SHT_NULL, 0, 0, b""), frame],  symbols: object.columns_of_symbols(symbols),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 13, kind: 10, symbol: 0, addend: 0)]]))
}

test a_cie_personality_function_gets_a_canonical_plt_in_a_position_dependent_executable {
  let machine = request.Amd64
  let built = dynamicout.parts([executable_object(machine)], eh_frame_base(machine), {}, machine, exec_request(), libc_like(machine, "__gxx_personality_v0", 2), {})?
  let plt = part_named(built, ".plt")
  var names: List[Str] = []
  for symbol in plt.symbols { names += [symbol.name] }
  assert "__gxx_personality_v0" in names
  assert "__gxx_personality_v0$plt" in names
}

test an_exec_copyrel_in_a_read_only_library_section_goes_to_relro {
  let machine = request.Amd64
  let object = call_object(machine, R_X86_64_PC32, "value", 1)
  let readonly = dynamic_symbol("value", 1, value: 16, size: 4, align: 8, readonly: true)
  let built = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library_of(machine, [readonly]), {})?
  assert part_holding(built, ".copyrel.rel.ro") != null
  assert part_holding(built, ".copyrel") == null
  let plain = dynamicout.parts([object], base_object(machine), {}, machine, exec_request(), library_of(machine, [dynamic_symbol("value", 1, value: 16, size: 4, align: 8)]), {})?
  assert part_holding(plain, ".copyrel") != null
  assert part_holding(plain, ".copyrel.rel.ro") == null
  let no_relro = dynamicout.parts([object], base_object(machine), {}, machine, {...exec_request(), z_relro: false}, library_of(machine, [readonly]), {})?
  assert part_holding(no_relro, ".copyrel") != null
  assert part_holding(no_relro, ".copyrel.rel.ro") == null
}
