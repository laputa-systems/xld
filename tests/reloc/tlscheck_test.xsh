use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.reloc.tlscheck

pure text() -> object.Section {
  object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, entry_size: 0, size: 32, link: 0, info: 0, data: b"")
}

pure tls_symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 4, bind: bind, kind: abi.STT_TLS, visibility: 0, place: place)
}

pure null_symbol() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

pure reloc(offset: Int, kind: Int, symbol: Int) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: 0)
}

pure obj(symbols: List[object.Symbol], first_global: Int, entries: List[object.Relocation]) -> object.Object {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let tdata = object.Section(name: ".tdata", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, align: 4, entry_size: 0, size: 4, link: 0, info: 0, data: b"\0\0\0\0")
  object.Object(name: "a.o",  machine: request.Arm64,  sections: [empty, text(), tdata],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections([[], entries, []]))
}

pure lines_of(result: Result[Unit, failure.LinkError]) -> List[Str] {
  match result {
    Ok(_) => []
    Err(failure.LinkError.Report {lines: lines, ..}) => lines
    Err(failure.LinkError.Unsupported {message: message, ..}) => [message]
    Err(_) => ["other"]
  }
}

test a_shared_output_refuses_every_local_exec_relocation_and_names_it {
  let foo = tls_symbol("foo", abi.STB_LOCAL, object.InSection(2))
  let unit = obj([null_symbol(), foo], 2, [reloc(0, 549, 1), reloc(4, 545, 1), reloc(8, 548, 1)])
  let lines = lines_of(tlscheck.validate([unit], {}, {}, request.Arm64, request.Shared))
  assert lines.len() == 3
  assert "R_AARCH64_TLSLE_ADD_TPREL_HI12" in lines[0]
  assert "R_AARCH64_TLSLE_MOVW_TPREL_G1" in lines[1]
  assert "R_AARCH64_TLSLE_MOVW_TPREL_G0_NC" in lines[2]
  assert "against `foo` can not be used when making a shared object; recompile with -fPIC" in lines[0]
}

test an_executable_refuses_local_exec_against_a_tls_symbol_a_library_defines {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit = obj([null_symbol(), foo], 1, [reloc(0, 551, 1)])
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let lines = lines_of(tlscheck.validate([unit], {}, imports, request.Arm64, request.Pie))
  assert lines.len() == 1
  assert lines[0] == "a.o:(.text): relocation R_AARCH64_TLSLE_ADD_TPREL_LO12_NC can not be used against imported TLS symbol `foo`"
}

test a_defined_tls_symbol_may_use_local_exec_in_an_executable {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let unit = obj([null_symbol(), foo], 1, [reloc(0, 551, 1)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  assert lines_of(tlscheck.validate([unit], sites, {}, request.Arm64, request.Pie)).is_empty()
}

test amd64_local_exec_relocations_are_named {
  let foo = tls_symbol("foo", abi.STB_LOCAL, object.InSection(2))
  let unit = obj([null_symbol(), foo], 2, [reloc(0, 23, 1), reloc(4, 18, 1)])
  let lines = lines_of(tlscheck.validate([unit], {}, {}, request.Amd64, request.Shared))
  assert lines.len() == 2
  assert "R_X86_64_TPOFF32" in lines[0]
  assert "R_X86_64_TPOFF64" in lines[1]
}
