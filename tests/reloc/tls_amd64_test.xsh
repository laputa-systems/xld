use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.linker.got
use src.reloc.amd64
use src.reloc.tlsrelax

const AMD64_TLSGD = 19
const AMD64_TLSLD = 20
const AMD64_DTPMOD64 = 16
const AMD64_DTPOFF64 = 17
const AMD64_DTPOFF32 = 21
const AMD64_GOTTPOFF = 22
const AMD64_TPOFF32 = 23
const AMD64_PLTOFF64 = 31
const AMD64_GOTPC32_TLSDESC = 34
const AMD64_TLSDESC_CALL = 35
const AMD64_PLT32 = 4
const AMD64_GOT64 = 27

pure raw(values: List[Int]) -> Bytes {
  bytes.from_ints(values) ?? b""
}

pure field(kind: Int, size: Int, symbol: Int, addend: Int, place: Int) -> Str {
  match amd64.encode(kind, bytes.zero(size) ?? b"", relocation.Operands(symbol: symbol, addend: addend, place: place)) {
    Ok(bytes) => bytes.hex()
    Err(problem) => problem.message
  }
}

test thread_local_relocation_widths_and_meanings {
  assert amd64.width(AMD64_TLSGD) == 4
  assert amd64.width(AMD64_TLSLD) == 4
  assert amd64.width(AMD64_DTPMOD64) == 8
  assert amd64.width(AMD64_DTPOFF64) == 8
  assert amd64.width(AMD64_DTPOFF32) == 4
  assert amd64.width(AMD64_GOTTPOFF) == 4
  assert amd64.width(AMD64_TPOFF32) == 4
  assert amd64.width(AMD64_PLTOFF64) == 8
  assert amd64.width(AMD64_GOT64) == 8
  assert amd64.width(AMD64_GOTPC32_TLSDESC) == 4
  assert amd64.width(AMD64_TLSDESC_CALL) == 0
  assert amd64.reference(AMD64_TLSGD) is relocation.TlsGd
  assert amd64.reference(AMD64_TLSLD) is relocation.ModuleSlot
  assert amd64.reference(AMD64_GOTPC32_TLSDESC) is relocation.Descriptor
  assert amd64.reference(AMD64_GOTTPOFF) is relocation.TpSlot
  assert amd64.reference(AMD64_PLTOFF64) is relocation.GotOffset
  assert amd64.reference(AMD64_GOT64) is relocation.SlotOffset
  assert amd64.call_through_plt(AMD64_PLT32)
  assert amd64.call_through_plt(AMD64_PLTOFF64)
}

test thread_local_pc_relative_fields_use_the_symbol_slot_and_place {
  # The lea of a general-dynamic sequence points at its two-word block.
  assert field(AMD64_TLSGD, 4, 8192, -4, 4096) == "fc0f0000"
  assert field(AMD64_TLSLD, 4, 4352, -4, 4096) == "fc000000"
  # A gottpoff load points at its thread-pointer slot, and a descriptor lea at its descriptor.
  assert field(AMD64_GOTTPOFF, 4, 4352, -4, 4096) == "fc000000"
  assert field(AMD64_GOTPC32_TLSDESC, 4, 4352, -4, 4096) == "fc000000"
  # Local-exec and descriptor immediates use the already resolved thread offset.
  assert field(AMD64_TPOFF32, 4, 0 - 16, 4, 0) == "f4ffffff"
  assert field(AMD64_DTPOFF32, 4, 32, 0, 0) == "20000000"
}

test thread_local_64_bit_fields {
  assert field(AMD64_DTPMOD64, 8, 1, 0, 0) == "0100000000000000"
  assert field(AMD64_DTPOFF64, 8, 32, 4, 0) == "2400000000000000"
  # PLTOFF64 holds the symbol's address minus the table's, plus the addend.
  assert field(AMD64_PLTOFF64, 8, 256, 2, 4096) == "0201000000000000"
  # GOT64 holds the slot's offset from the table, plus the addend.
  assert field(AMD64_GOT64, 8, 64, 2, 4096) == "4200000000000000"
}

pure tls_symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 4, bind: bind, kind: abi.STT_TLS, visibility: 0, place: place)
}

pure null_symbol() -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Absolute)
}

pure reloc(offset: Int, kind: Int, symbol: Int, addend: Int = 0) -> object.Relocation {
  object.Relocation(offset: offset, kind: kind, symbol: symbol, addend: addend)
}

pure amd64_unit(symbols: List[object.Symbol], first_global: Int, data: Bytes, entries: List[object.Relocation]) -> object.Object {
  let empty = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let text = object.Section(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 1, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
  let tdata = object.Section(name: ".tdata", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, align: 4, entry_size: 0, size: 4, link: 0, info: 0, data: bytes.zero(4) ?? b"")
  object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty, text, tdata],  symbols: object.columns_of_symbols(symbols),  first_global: first_global,  relocations: object.columns_of_relocation_sections([[], entries, []]))
}

test a_general_dynamic_block_reserves_two_slots_and_fills_its_offset {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit = amd64_unit([null_symbol(), foo], 1, bytes.zero(16) ?? b"", [reloc(4, AMD64_TLSGD, 1, -4)])
  let slots = got.slots([unit], request.Amd64, true)
  assert slots.len() == 1
  assert (slots.get("gd:g:foo") ?? -1) == 0
  let part = got.part([unit], {}, request.Amd64, true)
  assert part.sections[0].size == 16
  assert part.symbols[1].name == "foo"
  assert part.relocations[0] == [object.Relocation(offset: 8, kind: AMD64_DTPOFF64, symbol: 1, addend: 0)]
}

test a_general_dynamic_block_needs_no_slot_in_a_static_output {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit = amd64_unit([null_symbol(), foo], 1, bytes.zero(16) ?? b"", [reloc(4, AMD64_TLSGD, 1, -4)])
  assert got.slots([unit], request.Amd64, false).is_empty()
}

test local_dynamic_blocks_are_rewritten_only_in_amd64_pie_and_exec {
  assert got.relaxes_tlsld(request.Amd64, request.Pie, true)
  assert got.relaxes_tlsld(request.Amd64, request.Exec, true)
  assert !got.relaxes_tlsld(request.Amd64, request.Pie, false)
  assert !got.relaxes_tlsld(request.Amd64, request.Shared, true)
  assert !got.relaxes_tlsld(request.Arm64, request.Pie, true)
}

pure relaxed(unit: object.Object, sites: Map[plan.Site], imports: Map[Bool], kind: request.OutputKind, z_dlopen: Bool = true, relax: Bool = true) -> object.Object {
  tlsrelax.relax([unit], sites, imports, request.Amd64, kind, relax, z_dlopen)[0]
}

test a_defined_general_dynamic_sequence_becomes_local_exec {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let call = object.Symbol(name: "__tls_get_addr", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let code = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0])
  let unit = amd64_unit([null_symbol(), foo, call], 1, code, [reloc(4, AMD64_TLSGD, 1, -4), reloc(12, AMD64_PLT32, 2, -4)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let output = relaxed(unit, sites, {}, request.Pie)
  assert output.sections[1].data.slice(0, length: 16).hex() == "64488b0425000000004881c000000000"
  assert object.relocation_kind(output.relocations[1], 0) == 0
  assert object.relocation_kind(output.relocations[1], 1) == AMD64_TPOFF32
  assert object.relocation_symbol(output.relocations[1], 1) == 1
  assert object.relocation_addend(output.relocations[1], 1) == 0
}

test an_imported_general_dynamic_sequence_becomes_initial_exec {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let call = object.Symbol(name: "__tls_get_addr", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let code = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0])
  let unit = amd64_unit([null_symbol(), foo, call], 1, code, [reloc(4, AMD64_TLSGD, 1, -4), reloc(12, AMD64_PLT32, 2, -4)])
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let output = relaxed(unit, {}, imports, request.Pie)
  assert output.sections[1].data.slice(0, length: 16).hex() == "64488b04250000000048030500000000"
  assert object.relocation_kind(output.relocations[1], 0) == 0
  assert object.relocation_kind(output.relocations[1], 1) == AMD64_GOTTPOFF
  assert object.relocation_symbol(output.relocations[1], 1) == 1
  assert object.relocation_addend(output.relocations[1], 1) == -4
}

test a_shared_library_keeps_general_dynamic_unless_dlopen_is_forbidden {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let call = object.Symbol(name: "__tls_get_addr", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let code = raw([102, 72, 141, 61, 0, 0, 0, 0, 102, 102, 72, 232, 0, 0, 0, 0])
  let unit = amd64_unit([null_symbol(), foo, call], 1, code, [reloc(4, AMD64_TLSGD, 1, -4), reloc(12, AMD64_PLT32, 2, -4)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let open = relaxed(unit, sites, {}, request.Shared, true)
  assert object.relocation_kind(open.relocations[1], 0) == AMD64_TLSGD
  assert open.sections[1].data.slice(0, length: 4).hex() == "66488d3d"
  let closed = relaxed(unit, sites, {}, request.Shared, false)
  assert object.relocation_kind(closed.relocations[1], 1) == AMD64_GOTTPOFF
}

test a_defined_initial_exec_load_becomes_a_thread_offset_immediate {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let unit = amd64_unit([null_symbol(), foo], 1, raw([72, 139, 5, 0, 0, 0, 0]), [reloc(3, AMD64_GOTTPOFF, 1, -4)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let output = relaxed(unit, sites, {}, request.Pie)
  assert output.sections[1].data.slice(0, length: 3).hex() == "48c7c0"
  assert object.relocation_kind(output.relocations[1], 0) == AMD64_TPOFF32
  assert object.relocation_addend(output.relocations[1], 0) == 0
  let extended = amd64_unit([null_symbol(), foo], 1, raw([76, 139, 13, 0, 0, 0, 0]), [reloc(3, AMD64_GOTTPOFF, 1, -4)])
  let widened = relaxed(extended, sites, {}, request.Pie)
  assert widened.sections[1].data.slice(0, length: 3).hex() == "49c7c1"
}

test an_imported_or_non_load_initial_exec_keeps_its_slot {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let unit = amd64_unit([null_symbol(), foo], 1, raw([72, 139, 5, 0, 0, 0, 0]), [reloc(3, AMD64_GOTTPOFF, 1, -4)])
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let imported = relaxed(unit, {}, imports, request.Pie)
  assert object.relocation_kind(imported.relocations[1], 0) == AMD64_GOTTPOFF
  let defined = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let add = amd64_unit([null_symbol(), defined], 1, raw([72, 3, 5, 0, 0, 0, 0]), [reloc(3, AMD64_GOTTPOFF, 1, -4)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let kept = relaxed(add, sites, {}, request.Pie)
  assert object.relocation_kind(kept.relocations[1], 0) == AMD64_GOTTPOFF
}

test a_large_model_general_dynamic_sequence_becomes_initial_exec_in_22_bytes {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.Undefined)
  let call = object.Symbol(name: "__tls_get_addr", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let code = raw([72, 141, 61, 0, 0, 0, 0, 72, 184, 0, 0, 0, 0, 0, 0, 0, 0, 72, 1, 216, 255, 208])
  let unit = amd64_unit([null_symbol(), foo, call], 1, code, [reloc(3, AMD64_TLSGD, 1, -4), reloc(9, AMD64_PLTOFF64, 2, 0)])
  var imports: Map[Bool] = {}
  imports["foo"] = true
  let output = relaxed(unit, {}, imports, request.Pie)
  assert output.sections[1].data.hex() == "64488b04250000000048030500000000660f1f440000"
  assert object.relocation_kind(output.relocations[1], 0) == 0
  assert object.relocation_kind(output.relocations[1], 1) == AMD64_GOTTPOFF
  assert object.relocation_offset(output.relocations[1], 1) == 12
  assert object.relocation_addend(output.relocations[1], 1) == -4
}

test a_large_model_general_dynamic_sequence_becomes_local_exec_in_22_bytes {
  let foo = tls_symbol("foo", abi.STB_GLOBAL, object.InSection(2))
  let call = object.Symbol(name: "__tls_get_addr", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined)
  let code = raw([72, 141, 61, 0, 0, 0, 0, 72, 184, 0, 0, 0, 0, 0, 0, 0, 0, 72, 1, 216, 255, 208])
  let unit = amd64_unit([null_symbol(), foo, call], 1, code, [reloc(3, AMD64_TLSGD, 1, -4), reloc(9, AMD64_PLTOFF64, 2, 0)])
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 1)
  let output = relaxed(unit, sites, {}, request.Pie)
  assert output.sections[1].data.hex() == "64488b0425000000004881c000000000660f1f440000"
  assert object.relocation_kind(output.relocations[1], 0) == 0
  assert object.relocation_kind(output.relocations[1], 1) == AMD64_TPOFF32
  assert object.relocation_offset(output.relocations[1], 1) == 12
  assert object.relocation_addend(output.relocations[1], 1) == 0
}
