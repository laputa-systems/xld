use src.contracts.abi
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.report.mapfile

const TEXT_ADDRESS = 2097408

pure section(name: Str, kind: Int, flags: Int, align: Int, size: Int) -> object.Section {
  object.Section(name: name, kind: kind, flags: flags, align: align, entry_size: 0, size: size, link: 0, info: 0, data: b"")
}

pure fixture() -> plan.Resolution {
  let text = section(".text", abi.SHT_PROGBITS, abi.SHF_ALLOC + abi.SHF_EXECINSTR, 4, 16)
  let symbol_x = object.Symbol(name: "$x", value: 0, size: 0, bind: abi.STB_LOCAL, kind: 0, visibility: 0, place: object.InSection(1))
  let main = object.Symbol(name: "main", value: 0, size: 16, bind: abi.STB_GLOBAL, kind: 2, visibility: 0, place: object.InSection(1))
  let unit = object.Object(
    name: "a.o",  machine: request.Amd64,  sections: [section("", abi.SHT_NULL, 0, 1, 0), text], 
    symbols: object.columns_of_symbols([symbol_x, main]),  first_global: 1,  relocations: object.columns_of_relocation_sections([[], []]), 
  )
  plan.Resolution(objects: [unit], sites: {main: plan.Site(object: 0, symbol: 1)})
}

pure layout() -> plan.Layout {
  let text = plan.Chunk(
    name: ".text", kind: abi.SHT_PROGBITS, flags: abi.SHF_ALLOC + abi.SHF_EXECINSTR, align: 4,
    address: TEXT_ADDRESS, offset: 256, size: 16, pieces: [plan.Piece(object: 0, section: 1, offset: 0)],
  )
  plan.Layout(
    chunks: [text],
    segments: [plan.Segment(kind: abi.PT_LOAD, flags: abi.PF_R + abi.PF_X, offset: 0, address: 2097152, file_size: 120, memory_size: 120, align: 4096)],
    addresses: [[null, TEXT_ADDRESS]],
    positions: [[null, null]],
    file_size: 272,
  )
}

proc rendered() -> List[Str] {
  match mapfile.lines(fixture(), layout(), false) {
    Ok(lines) => lines
    Err(problem) => {
      assert false, problem.message
      []
    }
  }
}

test map_layout_has_donor_header_and_pseudo_sections {
  let lines = rendered()
  assert lines[0] == "               VMA       Size Align Out     In      Symbol"
  assert lines[1] == "          0x200000         64     8 EHDR"
  assert lines[2] == "          0x200040         56     8 PHDR"
  let last = lines[lines.len() - 1]
  assert last.ends_with(" SHDR")
  assert last.starts_with((" ".repeat(17) ?? "") + "0 ")
}

test map_lists_input_section_and_symbols {
  let lines = rendered()
  assert lines.len() >= 7
  assert lines[3] == f"          0x200100         16     4 .text"
  assert lines[4] == f"          0x200100         16     4         a.o:(.text)"
  assert lines[5] == f"          0x200100          0     0                 $x"
  assert lines[6] == f"          0x200100          0     0                 main"
}

test map_writes_zero_address_as_zero {
  let lines = rendered()
  var symtab = ""
  for line in lines {
    if line.ends_with(" .symtab") { symtab = line }
  }
  assert !symtab.is_empty()
  assert symtab.starts_with((" ".repeat(17) ?? "") + "0 ")
}
