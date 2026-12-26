use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.emit.late
use src.layout.arrange

const SYMBOL_SIZE = 24
const DYNSYM = 11

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

test a_defined_thread_local_dynamic_symbol_holds_its_offset_in_the_template {
  let user = object.Object(
    name: "a.o",  machine: request.Arm64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, b""),
      section(".tdata", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE + abi.SHF_TLS, 4, 4, b"x\0\0\0"),
    ], 
    symbols: object.columns_of_symbols([object.Symbol(name: "x", value: 0, size: 1, bind: abi.STB_GLOBAL, kind: abi.STT_TLS, visibility: 0, place: object.InSection(1))]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], []]), 
  )
  let linker = object.Object(
    name: "<linker>",  machine: request.Arm64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, b""),
      section(".dynsym", DYNSYM, abi.SHF_ALLOC, 8, 2 * SYMBOL_SIZE, bytes.zero(2 * SYMBOL_SIZE) ?? b""),
    ], 
    symbols: object.columns_of_symbols([object.Symbol(name: "x", value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: SYMBOL_SIZE + 8, kind: 257, symbol: 0, addend: 0)]]), 
  )
  let resolution = plan.Resolution(objects: [user, linker], sites: {x: plan.Site(object: 0, symbol: 0)})
  let layout = arrange.arrange(resolution, request.Arm64, request.Limits(), request.Static)?
  let contents = late.contents(resolution, layout, plan.Piece(object: 1, section: 1, offset: 0))?
  let data = contents ?? b""
  assert data.len() == 2 * SYMBOL_SIZE
  var tdata_index = 0
  for position, chunk in layout.chunks {
    if chunk.name == ".tdata" { tdata_index = position + 1 }
  }
  assert tdata_index > 0
  assert (bytes.unpack_le(data, width: 2, offset: SYMBOL_SIZE + 6) ?? -1) == tdata_index
  assert (bytes.unpack_le(data, width: 8, offset: SYMBOL_SIZE + 8) ?? -1) == 0
}
