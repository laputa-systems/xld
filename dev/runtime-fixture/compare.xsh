##! Compares two statically linked ELF64 AArch64 executables for structural and semantic integrity.
##! Static exec (ET_EXEC, no PT_DYNAMIC) and static PIE (ET_DYN with PT_DYNAMIC and .rela.dyn)
##! are both accepted; the two files must be the same kind.
##! Usage: xsh compare.xsh -- REFERENCE CANDIDATE. Exit 1 lists every difference.

const ET_EXEC = 2
const ET_DYN = 3
const EM_AARCH64 = 183
const PT_LOAD = 1
const PT_DYNAMIC = 2
const PT_INTERP = 3
const PT_GNU_STACK = 1685382481
const PF_X = 1
const PF_W = 2
const PF_R = 4
const SHT_NULL = 0
const SHT_SYMTAB = 2
const SHT_STRTAB = 3
const SHT_RELA = 4
const SHT_REL = 9
const SHT_NOBITS = 8
const SHT_GROUP = 17
const SHT_SYMTAB_SHNDX = 18
const SHF_WRITE = 1
const SHF_ALLOC = 2
const SHF_EXECINSTR = 4
const SHN_UNDEF = 0
const SHN_ABS = 65521
const SHN_XINDEX = 65535
const STB_LOCAL = 0
const STB_WEAK = 2
const STT_TLS = 6

type Segment = {kind: Int, flags: Int, offset: Int, address: Int, file_size: Int, memory_size: Int, align: Int}
type Section = {name: Str, kind: Int, flags: Int, address: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}
type Symbol = {name: Str, value: Int, size: Int, bind: Int, kind: Int, shndx: Int}
type Elf = {data: Bytes, kind: Int, machine: Int, entry: Int, segments: List[Segment], sections: List[Section], symbols: List[Symbol]}

pure u(data: Bytes, at: Int, width: Int) -> Int {
  if at < 0 or at + width > data.len() { return -1 }
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

pure text_at(table: Bytes, offset: Int) -> Str {
  if offset <= 0 or offset >= table.len() { return "" }
  let end = table.find(b"\0", start: offset) ?? table.len()
  table[offset..end].decode_lossy()
}

pure read_segments(data: Bytes) -> List[Segment] {
  var segments: List[Segment] = []
  let table = u(data, 32, 8)
  let count = u(data, 56, 2)
  let entry_size = u(data, 54, 2)
  for index in range(count) {
    let at = table + index * entry_size
    segments += [Segment(
      kind: u(data, at, 4),
      flags: u(data, at + 4, 4),
      offset: u(data, at + 8, 8),
      address: u(data, at + 16, 8),
      file_size: u(data, at + 32, 8),
      memory_size: u(data, at + 40, 8),
      align: u(data, at + 48, 8),
    )]
  }
  segments
}

pure read_sections(data: Bytes) -> List[Section] {
  let table = u(data, 40, 8)
  let count = u(data, 60, 2)
  let entry_size = u(data, 58, 2)
  let string_index = u(data, 62, 2)
  if table <= 0 or count <= 0 or string_index <= 0 or string_index >= count { return [] }
  let names_at = table + string_index * entry_size
  let names_offset = u(data, names_at + 24, 8)
  let names_size = u(data, names_at + 32, 8)
  if names_offset < 0 or names_size < 0 or names_offset + names_size > data.len() { return [] }
  let names = data.slice(names_offset, length: names_size)
  var sections: List[Section] = []
  for index in range(count) {
    let at = table + index * entry_size
    sections += [Section(
      name: text_at(names, u(data, at, 4)),
      kind: u(data, at + 4, 4),
      flags: u(data, at + 8, 8),
      address: u(data, at + 16, 8),
      offset: u(data, at + 24, 8),
      size: u(data, at + 32, 8),
      link: u(data, at + 40, 4),
      info: u(data, at + 44, 4),
      align: u(data, at + 48, 8),
      entry_size: u(data, at + 56, 8),
    )]
  }
  sections
}

pure read_symbols(data: Bytes, sections: List[Section]) -> List[Symbol] {
  var result: List[Symbol] = []
  for section in sections {
    if section.kind != SHT_SYMTAB { continue }
    if section.link <= 0 or section.link >= sections.len() { return [] }
    let strings = sections[section.link]
    if strings.kind != SHT_STRTAB or strings.offset < 0 or strings.size < 0 or strings.offset + strings.size > data.len() { return [] }
    if section.offset < 0 or section.size < 0 or section.offset + section.size > data.len() { return [] }
    let strings_data = data.slice(strings.offset, length: strings.size)
    let table = data.slice(section.offset, length: section.size)
    for index in range(table.len() / 24) {
      let at = index * 24
      let info = table.byte_at(at + 4) ?? 0
      result += [Symbol(
        name: text_at(strings_data, u(table, at, 4)),
        value: u(table, at + 8, 8),
        size: u(table, at + 16, 8),
        bind: info / 16,
        kind: info % 16,
        shndx: u(table, at + 6, 2),
      )]
    }
  }
  result
}

pure parse_elf(data: Bytes) -> Elf {
  Elf(
    data: data,
    kind: u(data, 16, 2),
    machine: u(data, 18, 2),
    entry: u(data, 24, 8),
    segments: read_segments(data),
    sections: read_sections(data),
    symbols: [],
  )
}

pure with_symbols(elf: Elf) -> Elf {
  {...elf, symbols: read_symbols(elf.data, elf.sections)}
}

pure section_named(sections: List[Section], name: Str) -> Section? {
  for section in sections {
    if section.name == name { return section }
  }
  null
}

pure symbol_named(symbols: List[Symbol], name: Str) -> Symbol? {
  for symbol in symbols {
    if symbol.name == name and symbol.shndx != SHN_UNDEF { return symbol }
  }
  null
}

pure in_executable(elf: Elf, address: Int) -> Bool {
  for segment in elf.segments {
    if segment.kind == PT_LOAD and segment.flags.word_and(PF_X) != 0 and address >= segment.address and address < segment.address + segment.file_size { return true }
  }
  false
}

pure segment_signature(elf: Elf) -> List[Str] {
  var loads: List[Str] = []
  var extras: List[Str] = []
  for segment in elf.segments {
    let perms = segment.flags.word_and(7)
    if segment.kind == PT_LOAD {
      if f"{perms}:{segment.align}" not in loads { loads += [f"{perms}:{segment.align}"] }
    } else if segment.kind != 6 {
      if f"{segment.kind}:{perms}" not in extras { extras += [f"{segment.kind}:{perms}"] }
    }
  }
  loads + extras
}

pure common_problems(label: Str, elf: Elf, em: Int, arch: Str) -> List[Str] {
  var problems: List[Str] = []
  let static_pie = elf.kind == ET_DYN
  if elf.kind != ET_EXEC and elf.kind != ET_DYN { problems += [f"{label}: ELF type is {elf.kind}, not ET_EXEC or ET_DYN"] }
  if elf.machine != em { problems += [f"{label}: machine is {elf.machine}, not {arch}"] }
  if elf.entry <= 0 { problems += [f"{label}: entry is zero"] }
  if !in_executable(elf, elf.entry) { problems += [f"{label}: entry {elf.entry} is outside executable file contents"] }
  if section_named(elf.sections, ".symtab") == null { problems += [f"{label}: no .symtab"] }
  var stack = -1
  var loads = 0
  var dynamic_segment = false
  var interp_segment = false
  for index, segment in elf.segments {
    if segment.offset < 0 or segment.file_size < 0 or segment.file_size > elf.data.len() or segment.offset > elf.data.len() - segment.file_size {
      problems += [f"{label}: segment {index} lies outside the file"]
    }
    if segment.memory_size < segment.file_size { problems += [f"{label}: segment {index} has memory size below file size"] }
    if segment.kind == PT_LOAD {
      loads += 1
      if segment.flags.word_and(PF_W) != 0 and segment.flags.word_and(PF_X) != 0 { problems += [f"{label}: load {index} is writable and executable"] }
      if segment.align < 1 or segment.align.word_and(segment.align - 1) != 0 { problems += [f"{label}: load {index} has alignment {segment.align}"] }
    }
    if segment.kind == PT_GNU_STACK { stack = segment.flags }
    if segment.kind == PT_DYNAMIC { dynamic_segment = true }
    if segment.kind == PT_INTERP { interp_segment = true }
  }
  if stack < 0 { problems += [f"{label}: no PT_GNU_STACK"] } else if stack.word_and(PF_X) != 0 { problems += [f"{label}: executable stack"] }
  if loads == 0 { problems += [f"{label}: no PT_LOAD"] }
  if static_pie {
    if !dynamic_segment { problems += [f"{label}: static PIE has no PT_DYNAMIC"] }
  } else {
    if dynamic_segment { problems += [f"{label}: static executable has PT_DYNAMIC"] }
  }
  if interp_segment { problems += [f"{label}: static executable has PT_INTERP"] }
  for index, section in elf.sections {
    if section.kind == SHT_RELA or section.kind == SHT_REL {
      let dynamic_relocs = static_pie and (section.name == ".rela.dyn" or section.name == ".rela.plt" or section.name == ".rel.dyn" or section.name == ".rel.plt")
      if !dynamic_relocs { problems += [f"{label}: relocation section {section.name} remains in output"] }
    }
    if section.kind == SHT_GROUP or section.kind == SHT_SYMTAB_SHNDX { problems += [f"{label}: input-only section {section.name} remains in output"] }
    if section.kind != SHT_NULL and section.kind != SHT_NOBITS and section.kind != SHT_SYMTAB_SHNDX and section.size > 0 {
      if section.offset < 0 or section.offset + section.size > elf.data.len() {
        problems += [f"{label}: section {index} ({section.name}) lies outside the file"]
      }
    }
  }
  let start = symbol_named(elf.symbols, "_start")
  if start == null { problems += [f"{label}: no defined _start symbol"] } else if start.value != elf.entry { problems += [f"{label}: _start is {start.value} but entry is {elf.entry}"] }
  if symbol_named(elf.symbols, "main") == null { problems += [f"{label}: no defined main symbol"] }
  for symbol in elf.symbols {
    if symbol.shndx == SHN_UNDEF {
      if symbol.name != "" and symbol.bind != STB_WEAK { problems += [f"{label}: undefined strong symbol {symbol.name}"] }
      continue
    }
    if symbol.shndx == SHN_ABS or (symbol.shndx >= SHN_ABS and symbol.shndx < SHN_XINDEX) { continue }
    if symbol.shndx >= elf.sections.len() { problems += [f"{label}: symbol {symbol.name} names missing section {symbol.shndx}"]; continue }
    if symbol.size == 0 or symbol.kind == STT_TLS { continue }
    let section = elf.sections[symbol.shndx]
    if section.flags.word_and(SHF_ALLOC) == 0 { continue }
    if symbol.value < section.address or symbol.value > section.address + section.size {
      problems += [f"{label}: symbol {symbol.name} value {symbol.value} lies outside section {section.name}"] }
  }
  problems
}

pure canonical_section(name: Str) -> Str {
  if name == ".got.plt" { return ".got" }
  if name.starts_with(".data.rel.ro.") { return ".data.rel.ro" }
  for base in [".rodata", ".text", ".data", ".bss", ".tdata", ".tbss", ".gcc_except_table"] {
    if name.starts_with(base + ".") { return base }
  }
  name
}

pure section_permission_map(elf: Elf) -> List[Str] {
  var rows: List[Str] = []
  for section in elf.sections {
    if section.kind == SHT_NULL or section.name == "" or section.flags.word_and(SHF_ALLOC) == 0 { continue }
    let row = f"{canonical_section(section.name)}:{section.kind}:{section.flags.word_and(7)}"
    if row not in rows { rows += [row] }
  }
  rows
}

pure compare_sections(reference: Elf, candidate: Elf) -> List[Str] {
  var rows: List[Str] = []
  let expected = section_permission_map(reference)
  let actual = section_permission_map(candidate)
  for row in expected {
    if row not in actual { rows += [f"section missing or different in candidate: {row}"] }
  }
  for row in actual {
    if row not in expected { rows += [f"section extra or different in candidate: {row}"] }
  }
  rows
}

pure compare_files(reference: Elf, candidate: Elf, em: Int, arch: Str) -> List[Str] {
  var problems: List[Str] = []
  problems += common_problems("reference", reference, em, arch)
  problems += common_problems("candidate", candidate, em, arch)
  if reference.kind != candidate.kind {
    problems += [f"ELF types differ: reference {reference.kind} candidate {candidate.kind}"]
  }
  let expected_segments = segment_signature(reference)
  let actual_segments = segment_signature(candidate)
  if expected_segments != actual_segments {
    problems += [f"segment signatures differ: reference {expected_segments.join(" ")} candidate {actual_segments.join(" ")}"]
  }
  problems += compare_sections(reference, candidate)
  problems
}

proc main() {
  if args.len() < 2 { fail "usage: compare.xsh -- REFERENCE CANDIDATE [TARGET]" }
  let target = if args.len() > 2 { args[2] } else { "aarch64" }
  let em = if target == "x86_64" { 62 } else { EM_AARCH64 }
  let arch = if target == "x86_64" { "x86-64" } else { "AArch64" }
  let reference_data = fp"{args[0]}".read_bytes()?
  let candidate_data = fp"{args[1]}".read_bytes()?
  let reference = with_symbols(parse_elf(reference_data))
  let candidate = with_symbols(parse_elf(candidate_data))
  if reference.data.len() < 64 or !reference.data.starts_with(b"\x7fELF\x02\x01\x01") { fail "reference: not ELF64 little-endian" }
  if candidate.data.len() < 64 or !candidate.data.starts_with(b"\x7fELF\x02\x01\x01") { fail "candidate: not ELF64 little-endian" }
  let problems = compare_files(reference, candidate, em, arch)
  for problem in problems { eprint f"compare: {problem}" }
  if !problems.is_empty() { exit 1 }
  print f"compare: equivalent semantics: segments {reference.segments.len()} sections {reference.sections.len()} symbols {reference.symbols.len()} entry {reference.entry}"
}

main()
