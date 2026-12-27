use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.layout.arrange
use src.reloc.apply
use src.resolve.symbols

const R_X86_64_PLTOFF64 = 31
const R_X86_64_CODE_4_GOTPCRELX = 43
const LIMITS = request.Limits()

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int, data: Bytes) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: data)
}

pure symbol(name: Str, bind: Int, kind: Int, visibility: Int, place: object.Place, value: Int = 0) -> object.Symbol {
  object.Symbol(name: name, value: value, size: 0, bind: bind, kind: kind, visibility: visibility, place: place)
}

pure word(data: Bytes, at: Int, width: Int) -> Int {
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

test a_plt_relative_offset_subtracts_the_table {
  let code = bytes.zero(8) ?? b""
  let caller = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, code.len(), code),
    ], 
    symbols: object.columns_of_symbols([
      symbol("_start", abi.STB_GLOBAL, 2, 0, object.InSection(1)),
      symbol("fn", abi.STB_GLOBAL, 2, 0, object.Undefined),
    ]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 0, kind: R_X86_64_PLTOFF64, symbol: 1, addend: 0)]]), 
  )
  let plt = section(".plt", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 16, 32, bytes.zero(32) ?? b"")
  let got = section(".got", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_WRITE, 8, 8, bytes.zero(8) ?? b"")
  let linker = object.Object(
    name: "<linker>", 
    machine: request.Amd64, 
    sections: [section("", abi.SHT_NULL, 0, 1, 0, b""), plt, got], 
    symbols: object.columns_of_symbols([symbol("fn", abi.STB_GLOBAL, 2, 0, object.InSection(1), 16)]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [], []]), 
  )
  let resolved = symbols.resolve([caller, linker])?
  var entries: Map[plan.Site] = {}
  entries["fn"] = plan.Site(object: 1, symbol: 0)
  let with_plt = {...resolved, plt: entries, output_kind: request.Exec}
  let layout = arrange.arrange(with_plt, request.Amd64, LIMITS, request.Exec)?
  let relocated = apply.relocated(with_plt, layout, 0, 1)?
  let plt_address = (layout.addresses[1][1] ?? 0) + 16
  let got_address = layout.addresses[1][2] ?? 0
  assert got_address != 0
  assert word(relocated, 0, 8) == plt_address - got_address, f"{word(relocated, 0, 8)} != {plt_address} - {got_address}"
}

test a_code_4_got_load_relaxes_to_lea {
  let code = bytes.from_ints([213, 72, 139, 5, 0, 0, 0, 0]) ?? b""
  let caller = object.Object(
    name: "a.o", 
    machine: request.Amd64, 
    sections: [
      section("", abi.SHT_NULL, 0, 1, 0, b""),
      section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 1, code.len(), code),
    ], 
    symbols: object.columns_of_symbols([symbol("foo", abi.STB_GLOBAL, 2, 0, object.InSection(1))]), 
    first_global: 0, 
    relocations: object.columns_of_relocation_sections([[], [object.Relocation(offset: 4, kind: R_X86_64_CODE_4_GOTPCRELX, symbol: 0, addend: -4)]]), 
  )
  var sites: Map[plan.Site] = {}
  sites["foo"] = plan.Site(object: 0, symbol: 0)
  let resolution = plan.Resolution(objects: [caller], sites: sites, output_kind: request.Static)
  let layout = plan.Layout(chunks: [], segments: [], addresses: [[null, 4096]], file_size: 0)
  let relocated = apply.relocated(resolution, layout, 0, 1)?
  assert relocated.hex() == "d5488d05f8ffffff", relocated.hex()
}
