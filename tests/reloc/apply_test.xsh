use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.reloc.apply

const PLTOFF64 = 31
const GOTPC64 = 29
const GOTOFF64 = 25

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure symbol(name: Str, bind: Int, place: object.Place) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: bind, kind: 0, visibility: 0, place: place)
}

test a_plt_call_and_table_offsets_use_the_dynamic_x86_64_plt_got_base {
  let empty = section("", abi.SHT_NULL, 0, 1, 0, b"")
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, 24, bytes.zero(24)?)
  let input = object.Object(name: "a.o",  machine: request.Amd64,  sections: [empty, text],  symbols: object.columns_of_symbols([symbol("", abi.STB_LOCAL, object.Absolute), symbol("printf", abi.STB_GLOBAL, object.Undefined), symbol("local", abi.STB_GLOBAL, object.InSection(1))]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: PLTOFF64, symbol: 1, addend: 0), object.Relocation(offset: 8, kind: GOTPC64, symbol: 1, addend: 9), object.Relocation(offset: 16, kind: GOTOFF64, symbol: 2, addend: 0)]]))
  let got = section(".got", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 8, 8, bytes.zero(8)?)
  let gotplt = section(".got.plt", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 8, 8, bytes.zero(8)?)
  let plt = section(".plt", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, 16, bytes.zero(16)?)
  let linker = object.Object(name: "<linker>",  machine: request.Amd64,  sections: [empty, got, gotplt, plt],  symbols: object.columns_of_symbols([symbol("printf", abi.STB_GLOBAL, object.InSection(3))]),  first_global: 0,  relocations: object.columns_of_relocation_sections([[], [], [], []]))
  var sites: Map[plan.Site] = {}
  sites["local"] = plan.Site(object: 0, symbol: 2)
  var plt_sites: Map[plan.Site] = {}
  plt_sites["printf"] = plan.Site(object: 1, symbol: 0)
  var imports: Map[Bool] = {}
  imports["printf"] = true
  let resolution = plan.Resolution(objects: [input, linker], sites: sites, imports: imports, plt: plt_sites, output_kind: request.Pie)
  let layout = plan.Layout(chunks: [], segments: [], addresses: [[null, 2048], [null, 4096, 8192, 12288]], file_size: 0)
  assert apply.relocated(resolution, layout, 0, 1)?.hex() == "0010000000000000011800000000000000e8ffffffffffff"
}
