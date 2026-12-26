use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.reloc.apply

const PLTOFF64 = 31
const TEXT = abi.SHF_ALLOC + abi.SHF_EXECINSTR
const WRITE = abi.SHF_ALLOC + abi.SHF_WRITE

pure section(name: Str, kind: Int, flags: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure null_section() -> object.Section {
  section("", abi.SHT_NULL, 0, 0, b"")
}

test a_large_model_plt_offset_is_measured_from_the_got {
  let caller = object.Object(
    name: "a.o", machine: request.Amd64,
    sections: [null_section(), section(".text", abi.SHT_PROGBITS, TEXT, 8, bytes.zero(8)?)],
    symbols: [
      object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.Undefined),
      object.Symbol(name: "printf", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: 0, place: object.Undefined),
    ],
    first_global: 1,
    relocations: [[], [object.Relocation(offset: 0, kind: PLTOFF64, symbol: 1, addend: 0)]],
  )
  let linker = object.Object(
    name: "<linker>", machine: request.Amd64,
    sections: [null_section(), section(".got", abi.SHT_PROGBITS, WRITE, 8, bytes.zero(8)?), section(".plt", abi.SHT_PROGBITS, TEXT, 16, bytes.zero(16)?)],
    symbols: [object.Symbol(name: "printf", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(2))],
    first_global: 0,
    relocations: [[], [], []],
  )
  var plt: Map[plan.Site] = {}
  plt["printf"] = plan.Site(object: 1, symbol: 0)
  let resolution = plan.Resolution(objects: [caller, linker], sites: {}, plt: plt, output_kind: request.Pie)
  let layout = plan.Layout(chunks: [], segments: [], addresses: [[null, 4096], [null, 8192, 12288]], file_size: 0)
  assert apply.relocated(resolution, layout, 0, 1)?.hex() == "0010000000000000"
}
