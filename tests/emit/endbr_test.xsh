use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.endbr

pure section(name: Str, flags: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: abi.SHT_PROGBITS, flags: flags, align: 4, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
}

pure object_with(landing: Bytes, relocations: List[object.Relocation]) -> object.Object {
  let text = bytes.concat([landing, bytes.zero(4) ?? b""])
  let data = bytes.zero(4) ?? b""
  let empty_section = object.Section(name: "", kind: abi.SHT_NULL, flags: 0, align: 1, entry_size: 0, size: 0, link: 0, info: 0, data: b"")
  let symbols = [
    object.Symbol(name: "main", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: abi.STT_FUNC, visibility: 0, place: object.InSection(1)),
  ]
  object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty_section, section(".text", abi.SHF_ALLOC + abi.SHF_EXECINSTR, text), section(".data", abi.SHF_ALLOC + abi.SHF_WRITE, data)],  symbols: object.columns_of_symbols(symbols),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], relocations, []]))
}

pure layout_of(unit: object.Object) -> plan.Layout {
  let code = plan.Chunk(name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4, address: 4096, offset: 8, size: 8, pieces: [plan.Piece(object: 0, section: 1, offset: 0)])
  let data = plan.Chunk(name: ".data", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: 4, address: 8192, offset: 16, size: 4, pieces: [plan.Piece(object: 0, section: 2, offset: 0)])
  plan.Layout(chunks: [code, data], segments: [], addresses: [[null, 4096, 8192]], file_size: 20, positions: [[null, 0, 0]])
}

pure resolution_of(unit: object.Object) -> plan.Resolution {
  plan.Resolution(objects: [unit], sites: {main: plan.Site(object: 0, symbol: 0)})
}

pure image_stream(unit: object.Object) -> Bytes {
  bytes.concat([bytes.zero(8) ?? b"", unit.sections[1].data, unit.sections[2].data, bytes.zero(4) ?? b""])
}

const X86_PAD = "f30f1efa"
const X86_NOP = "0f1f4000"
const ARM_PAD = "5f2403d5"
const ARM_NOP = "1f2003d5"

pure rewritten(unit: object.Object, machine: request.Machine, entry: Str) -> Str {
  let wanted = request.Request(inputs: [], limits: request.Limits(), entry: entry, machine: machine)
  match endbr.rewrite(resolution_of(unit), layout_of(unit), machine, wanted, image_stream(unit)) {
    Ok(data) => data.slice(8, length: 4).hex()
    Err(_) => "error"
  }
}

test x86_landing_pads_are_replaced_unless_address_taken {
  let unit = object_with(b"\xf3\x0f\x1e\xfa", [])
  assert rewritten(unit, request.Amd64, "_start") == X86_NOP
  assert rewritten(unit, request.Amd64, "main") == X86_PAD
  let taken = object_with(b"\xf3\x0f\x1e\xfa", [object.Relocation(offset: 0, kind: 2, symbol: 0, addend: 0)])
  assert rewritten(taken, request.Amd64, "_start") == X86_PAD
  let called = object_with(b"\xf3\x0f\x1e\xfa", [object.Relocation(offset: 0, kind: 4, symbol: 0, addend: 0)])
  assert rewritten(called, request.Amd64, "_start") == X86_NOP
}

test arm64_landing_pads_use_for_arm64 {
  let unit = object_with(b"\x5f\x24\x03\xd5", [])
  assert rewritten(unit, request.Arm64, "_start") == ARM_NOP
  assert rewritten(unit, request.Arm64, "main") == ARM_PAD
}
