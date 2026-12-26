##! The map file: output sections, their input sections and symbols, in the donor's text.
##! Donor: mold elf/mapfile.rs `print_map`.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.emit.sections
use src.emit.strtab
use src.emit.symbols
use src.layout.arrange
use src.report.paths

const HEADER = "               VMA       Size Align Out     In      Symbol"
const ELF_HEADER_SIZE = 64
const PROGRAM_HEADER_SIZE = 56
const SECTION_HEADER_SIZE = 64
const LINKER = "<linker>"

pure pad_left(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing <= 0 { return text }
  let spaces = " ".repeat(missing) ?? ""
  spaces + text
}

pure hex_text(value: Int) -> Str {
  if value == 0 { return "0" }
  let letters = ["a", "b", "c", "d", "e", "f"]
  var rest = value
  var digits: List[Str] = []
  while rest > 0 {
    let digit = rest % 16
    digits += [if digit < 10 { f"{digit}" } else { letters[digit - 10] }]
    rest = rest / 16
  }
  var out = "0x"
  for index in range(digits.len()) {
    out += digits[digits.len() - 1 - index]
  }
  out
}

pure address(value: Int) -> Str {
  pad_left(hex_text(value), 18)
}

pure field(value: Int, width: Int) -> Str {
  pad_left(f"{value}", width)
}

# One symbol defined in an input section.
type Mark = {index: Int, value: Int, name: Str}

pure winner(resolution: plan.Resolution, owner: Int, index: Int, name: Str) -> Bool {
  if index < resolution.objects[owner].first_global { return true }
  match resolution.sites.get(name) {
    Ok(site) => site.object == owner and site.symbol == index
    Err(_) => false
  }
}

# The symbols of one input section, sorted by their value.
pure marks(resolution: plan.Resolution, owner: Int, section: Int) -> List[Mark] {
  let unit = resolution.objects[owner]
  var found: List[Mark] = []
  if unit.name == LINKER { return found }
  let table = unit.symbols
  for index in range(object.symbol_count(table)) {
    if object.symbol_kind(table, index) == abi.STT_SECTION { continue }
    let at = object.symbol_in_section(table, index)
    if at == null { continue }
    if (at ?? 0) != section { continue }
    let name = table.names[index]
    if !winner(resolution, owner, index, name) { continue }
    found += [Mark(index: index, value: table.values[index], name: name)]
  }
  found |> sort-by { |mark| mark.value }
}

pure symbol_address(resolution: plan.Resolution, layout: plan.Layout, owner: Int, index: Int, value: Int, alloc: Bool) -> Result[Int, failure.LinkError] {
  if !alloc { return Ok(value) }
  arrange.symbol_address(resolution, layout, plan.Site(object: owner, symbol: index))
}

pure piece_lines(resolution: plan.Resolution, layout: plan.Layout, chunk: plan.Chunk) -> Result[List[Str], failure.LinkError] {
  var lines: List[Str] = []
  let alloc = chunk.flags.word_and(abi.SHF_ALLOC) != 0
  for piece in chunk.pieces {
    let unit = resolution.objects[piece.object]
    if unit.name == LINKER { continue }
    let section = unit.sections[piece.section]
    # A merged section's members are fragments, not input sections, so the donor's map lists none of them.
    if section.flags.word_and(abi.SHF_MERGE) != 0 { continue }
    let addr = if alloc { chunk.address + piece.offset } else { 0 }
    let align = if section.align > 0 { section.align } else { 1 }
    lines += [f"{address(addr)}{field(section.size, 11)}{field(align, 6)}         {paths.label(unit.name)}:({section.name})"]
    for mark in marks(resolution, piece.object, piece.section) {
      let sym_addr = symbol_address(resolution, layout, piece.object, mark.index, mark.value, alloc)?
      lines += [f"{address(sym_addr)}          0     0                 {mark.name}"]
    }
  }
  lines
}

pure shstrtab_size(layout: plan.Layout, stripped: Bool) -> Int {
  var names = [chunk.name for chunk in layout.chunks]
  if !stripped { names += [".symtab", ".strtab"] }
  names += [".shstrtab"]
  let strings = strtab.build(names)
  strings.data.len()
}

## The lines of a map file, without line endings. stripped leaves .symtab and .strtab out, as the image does. rules
## shapes the symbol table it sizes and whether section headers are listed. binary is a raw --oformat=binary output
## with no ELF headers, symbol table or section headers.
export pure lines(resolution: plan.Resolution, layout: plan.Layout, stripped: Bool, rules: symbols.Rules = symbols.Rules(), binary: Bool = false) -> Result[List[Str], failure.LinkError] {
  var out = [HEADER]
  if !binary {
    let loads = layout.segments |> where .kind == abi.PT_LOAD
    let base = if loads.is_empty() { 0 } else { loads[0].address }
    let phdr_size = PROGRAM_HEADER_SIZE * layout.segments.len()
    out += [f"{address(base)}{field(ELF_HEADER_SIZE, 11)}{field(8, 6)} EHDR"]
    out += [f"{address(base + ELF_HEADER_SIZE)}{field(phdr_size, 11)}{field(8, 6)} PHDR"]
  }
  for chunk in layout.chunks {
    out += [f"{address(chunk.address)}{field(chunk.size, 11)}{field(chunk.align, 6)} {chunk.name}"]
    out += piece_lines(resolution, layout, chunk)?
  }
  if binary { return Ok(out) }
  var tables: sections.Tables? = null
  if !stripped { tables = symbols.build(resolution, layout, false, rules)? }
  let tail = sections.tail(layout, tables, layout.file_size, rules.headers)?
  let zero = address(0)
  if rules.headers {
    out += [f"{zero}{field(shstrtab_size(layout, stripped), 11)}{field(1, 6)} .shstrtab"]
  }
  if tables != null {
    out += [f"{zero}{field(tables.strtab.len(), 11)}{field(1, 6)} .strtab"]
    out += [f"{zero}{field(tables.symtab.len(), 11)}{field(8, 6)} .symtab"]
  }
  if rules.headers {
    out += [f"{zero}{field(SECTION_HEADER_SIZE * tail.count, 11)}{field(8, 6)} SHDR"]
  }
  Ok(out)
}
