use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.reloc.tlsrelax

const ARM64_TLSDESC_ADR_PAGE21 = 562
const ARM64_TLSDESC_LD64_LO12 = 563
const ARM64_TLSDESC_ADD_LO12 = 564
const ARM64_TLSDESC_CALL = 569
const ARM64_TLSLE_MOVW_TPREL_G1 = 545
const ARM64_TLSLE_MOVW_TPREL_G0_NC = 548
const ARM64_TLSIE_ADR_GOTTPREL_PAGE21 = 541
const ARM64_TLSIE_LD64_GOTTPREL_LO12_NC = 542
const AMD64_GOTPC32_TLSDESC = 34
const AMD64_TLSDESC_CALL = 35
const AMD64_TPOFF32 = 23
const AMD64_GOTTPOFF = 22
const AMD64_TLSGD = 19
const AMD64_PLT32 = 4

pure reloc(offset: Int, kind: Int, symbol: Int, addend: Int = 0) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: addend)
}

pure arm64_unit(symbols: List[object.Symbol], first_global: Int, entries: List[object.Relocation]) -> object.Object {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, entry_size: 0, size: 32, link: 0, info: 0, data: bytes.zero(32) ?? b"")
  object.Object(name: "a.o",  machine: request.Arm64,  sections: [empty, text],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections([[], entries]))
}

pure null_symbol() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

pure tls_symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 4, bind: bind, kind: abi.STT_TLS, visibility: 0, place: place)
}

pure tlsdesc() -> List[object.Relocation] {
  [reloc(8, ARM64_TLSDESC_ADR_PAGE21, 1), reloc(12, ARM64_TLSDESC_LD64_LO12, 1), reloc(16, ARM64_TLSDESC_ADD_LO12, 1), reloc(20, ARM64_TLSDESC_CALL, 1)]
}

test a_local_defined_descriptor_becomes_local_exec_in_a_pie {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(0))
  let unit = arm64_unit([null_symbol(), foo], 1, tlsdesc())
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let output = tlsrelax.relax([unit], sites, {}, request.Arm64, request.Pie, true, true)
  let section = output[0].sections[1]
  assert section.data.slice(8, length: 16).hex() == "1f2003d51f2003d50000a0d2000080f2"
  assert object.relocation_kind(output[0].relocations[1], 0) == 0
  assert object.relocation_kind(output[0].relocations[1], 1) == 0
  assert object.relocation_kind(output[0].relocations[1], 2) == ARM64_TLSLE_MOVW_TPREL_G1
  assert object.relocation_kind(output[0].relocations[1], 3) == ARM64_TLSLE_MOVW_TPREL_G0_NC
}

test an_imported_descriptor_becomes_initial_exec_in_a_pie {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit = arm64_unit([null_symbol(), foo], 1, tlsdesc())
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let output = tlsrelax.relax([unit], {}, imports, request.Arm64, request.Pie, true, true)
  let section = output[0].sections[1]
  assert section.data.slice(8, length: 16).hex() == "1f2003d51f2003d500000090000040f9"
  assert object.relocation_kind(output[0].relocations[1], 2) == ARM64_TLSIE_ADR_GOTTPREL_PAGE21
  assert object.relocation_kind(output[0].relocations[1], 3) == ARM64_TLSIE_LD64_GOTTPREL_LO12_NC
}

test a_shared_library_keeps_descriptors_unless_dlopen_is_forbidden {
  let foo = tls_symbol("foo", abi.STB_LOCAL, object.InSection(0))
  let unit = arm64_unit([null_symbol(), foo], 2, tlsdesc())
  let open = tlsrelax.relax([unit], {}, {}, request.Arm64, request.Shared, true, true)
  assert open[0].sections[1].data.slice(8, length: 16).hex() == "00000000000000000000000000000000"
  assert object.relocation_kind(open[0].relocations[1], 0) == ARM64_TLSDESC_ADR_PAGE21
  let closed = tlsrelax.relax([unit], {}, {}, request.Arm64, request.Shared, true, false)
  assert object.relocation_kind(closed[0].relocations[1], 2) == ARM64_TLSIE_ADR_GOTTPREL_PAGE21
}

test no_relax_leaves_descriptors_alone {
  let foo = tls_symbol("foo", abi.STB_LOCAL, object.InSection(0))
  let unit = arm64_unit([null_symbol(), foo], 2, tlsdesc())
  let output = tlsrelax.relax([unit], {}, {}, request.Arm64, request.Pie, false, true)
  assert object.relocation_kind(output[0].relocations[1], 0) == ARM64_TLSDESC_ADR_PAGE21
  assert output[0].sections[1].data.slice(8, length: 4).hex() == "00000000"
}

test amd64_descriptor_relaxation_replaces_the_lea_and_the_call {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let code = bytes.from_ints([72, 141, 5, 0, 0, 0, 0, 255, 16, 144, 144, 144, 144, 144, 144, 144]) ?? b""
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 1, entry_size: 0, size: 16, link: 0, info: 0, data: code)
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(1))
  let unit = object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty, text],  symbols: object.columns_of_symbols([null_symbol(), foo]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], [reloc(3, AMD64_GOTPC32_TLSDESC, 1, -4), reloc(7, AMD64_TLSDESC_CALL, 1)]]))
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let local = tlsrelax.relax([unit], sites, {}, request.Amd64, request.Pie, true, true)
  assert local[0].sections[1].data.slice(0, length: 9).hex() == "48c7c0000000006690"
  assert object.relocation_kind(local[0].relocations[1], 0) == AMD64_TPOFF32
  assert object.relocation_addend(local[0].relocations[1], 0) == 0
  assert object.relocation_kind(local[0].relocations[1], 1) == 0
  let foo2 = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit2 = object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty, text],  symbols: object.columns_of_symbols([null_symbol(), foo2]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], [reloc(3, AMD64_GOTPC32_TLSDESC, 1, -4), reloc(7, AMD64_TLSDESC_CALL, 1)]]))
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let initial = tlsrelax.relax([unit2], {}, imports, request.Amd64, request.Pie, true, true)
  assert initial[0].sections[1].data.slice(0, length: 9).hex() == "488b05000000006690"
  assert object.relocation_kind(initial[0].relocations[1], 0) == AMD64_GOTTPOFF
}

test amd64_general_dynamic_relaxation_keeps_the_input_relocations {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let code = bytes.from_ints([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0]) ?? b""
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 1, entry_size: 0, size: 16, link: 0, info: 0, data: code)
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(1))
  let unit = object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty, text],  symbols: object.columns_of_symbols([null_symbol(), foo]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], [reloc(4, AMD64_TLSGD, 1, -4), reloc(12, AMD64_PLT32, 1, -4)]]))
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let output = tlsrelax.relax([unit], sites, {}, request.Amd64, request.Exec, true, false)
  let entries = output[0].relocations[1]
  assert object.relocation_kind(entries, 0) == 0
  assert object.relocation_kind(entries, 1) == AMD64_TPOFF32
  let first = object.relocation_source(entries, 0) ?? object.SourceRelocation(offset: 0, kind: 0, symbol: 0, addend: 0)
  assert first.kind == AMD64_TLSGD and first.offset == 4 and first.symbol == 1 and first.addend == -4
  let second = object.relocation_source(entries, 1) ?? object.SourceRelocation(offset: 0, kind: 0, symbol: 0, addend: 0)
  assert second.kind == AMD64_PLT32 and second.offset == 12 and second.symbol == 1 and second.addend == -4
}
