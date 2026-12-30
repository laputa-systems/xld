# Checks that a linked ELF image is one a loader can trust. Shares no code with src, so it can judge it.
# Usage: xsh verify.xsh -- FILE [--no-relro]. Exit 1 lists every violated rule.
# Beyond the format rules, it checks the hardening the image asks the loader for: a non-executable stack, no
# writable-and-executable load, PT_GNU_RELRO covering every section made read-only after relocation with the
# donor's .relro_padding zero tail (static Executables included), BIND_NOW made read-only, and a static PIE
# that carries its .rela.dyn table. --no-relro says the link asked for -z norelro: a missing PT_GNU_RELRO is
# then allowed (one that is present is still checked), and the BIND_NOW rule is not applied.

type Load = {flags: Int, offset: Int, address: Int, file_size: Int, memory_size: Int, align: Int}
type Section = {name: Str, kind: Int, flags: Int, address: Int, offset: Int, size: Int}

const PF_X = 1
const PF_W = 2
const PF_R = 4
const PT_LOAD = 1
const PT_DYNAMIC = 2
const PT_INTERP = 3
const PT_GNU_RELRO = 1685382482
const SHF_WRITE = 1
const SHF_ALLOC = 2
const SHT_DYNAMIC = 6
const SHT_NOBITS = 8
const DT_NULL = 0
const DT_BIND_NOW = 24
const DT_FLAGS = 30
const DT_FLAGS_1 = 1879048187
const DF_BIND_NOW = 8
const DF_1_NOW = 1

pure u(data: Bytes, at: Int, width: Int) -> Int {
  if at < 0 or at + width > data.len() { return -1 }
  bytes.unpack_le(data, width: width, offset: at) ?? -1
}

pure segment_problems(data: Bytes) -> List[Str] {
  var problems: List[Str] = []
  let table = u(data, 32, 8)
  let count = u(data, 56, 2)
  let kind = u(data, 16, 2)
  let entry = u(data, 24, 8)
  if u(data, 54, 2) != 56 or table < 64 or count < 1 or table + count * 56 > data.len() { return ["program header table lies outside the file"] }
  var loads: List[Load] = []
  var stack = -1
  for index in range(count) {
    let at = table + index * 56
    let segment = u(data, at, 4)
    let load = Load(flags: u(data, at + 4, 4), offset: u(data, at + 8, 8), address: u(data, at + 16, 8), file_size: u(data, at + 32, 8), memory_size: u(data, at + 40, 8), align: u(data, at + 48, 8))
    if load.offset < 0 or load.file_size < 0 or load.file_size > data.len() or load.offset > data.len() - load.file_size { problems += [f"segment {index} lies outside the file"] }
    if load.memory_size < load.file_size { problems += [f"segment {index}: memory size is below file size"] }
    if segment == 1685382481 { stack = load.flags }
    if segment == 1 { loads += [load] }
  }
  if stack < 0 { problems += ["no PT_GNU_STACK, so the stack may be executable"] } else if stack.word_and(PF_X) != 0 { problems += ["the stack is executable"] }
  if loads.is_empty() { problems += ["nothing is loaded"] }
  var end = -1
  var entry_is_code = false
  for index, load in loads {
    if load.align < 1 or load.align.word_and(load.align - 1) != 0 { problems += [f"load {index} has alignment {load.align}"]; continue }
    if (load.address - load.offset) % load.align != 0 { problems += [f"load {index}: address and file offset differ modulo the alignment"] }
    if load.flags.word_and(PF_W) != 0 and load.flags.word_and(PF_X) != 0 { problems += [f"load {index} is writable and executable"] }
    let first_page = load.address / 4096
    if first_page * 4096 < end { problems += [f"load {index} overlaps the previous load or shares a page with it"] }
    end = load.address + load.memory_size
    if load.flags.word_and(PF_X) != 0 and entry >= load.address and entry < load.address + load.file_size { entry_is_code = true }
  }
  if !entry_is_code and (kind == 2 or entry != 0) { problems += [f"entry point {entry} is not in executable file contents"] }
  problems
}

pure section_problems(data: Bytes) -> List[Str] {
  var problems: List[Str] = []
  let table = u(data, 40, 8)
  let count = u(data, 60, 2)
  if table == 0 and count == 0 { return problems }
  if u(data, 58, 2) != 64 or table < 64 or table + count * 64 > data.len() { return ["section header table lies outside the file"] }
  if u(data, 62, 2) >= count { problems += ["section name table index is out of range"] }
  let segments = u(data, 32, 8)
  let relocatable = u(data, 16, 2) == 1
  for index in range(1, count) {
    let at = table + index * 64
    let kind = u(data, at + 4, 4)
    let flags = u(data, at + 8, 8)
    let address = u(data, at + 16, 8)
    let offset = u(data, at + 24, 8)
    let size = u(data, at + 32, 8)
    let align = u(data, at + 48, 8)
    if u(data, at + 40, 4) >= count { problems += [f"section {index} links to a missing section"] }
    if kind != 8 and (offset < 0 or size < 0 or size > data.len() or offset > data.len() - size) { problems += [f"section {index} lies outside the file"]; continue }
    if relocatable or flags.word_and(2) == 0 or size == 0 or flags.word_and(1024) != 0 { continue }
    if align > 1 and address % align != 0 { problems += [f"section {index} is misaligned"] }
    var covered = false
    for segment in range(u(data, 56, 2)) {
      let header = segments + segment * 56
      let start = u(data, header + 16, 8)
      if u(data, header, 4) != 1 or address < start or address + size > start + u(data, header + 40, 8) { continue }
      covered = true
      if kind != 8 and offset - address != u(data, header + 8, 8) - start { problems += [f"section {index}: its file offset disagrees with its segment"] }
      if flags.word_and(1) != 0 and u(data, header + 4, 4).word_and(PF_W) == 0 { problems += [f"section {index} is writable but its segment is not"] }
      if flags.word_and(4) != 0 and u(data, header + 4, 4).word_and(PF_X) == 0 { problems += [f"section {index} is code but its segment is not executable"] }
    }
    if !covered { problems += [f"section {index} is not covered by a loaded segment"] }
  }
  problems
}

pure section_name(names: Bytes, offset: Int) -> Str {
  if offset <= 0 or offset >= names.len() { return "" }
  let end = names.find(b"\0", start: offset) ?? names.len()
  names[offset..end].decode_lossy()
}

pure sections(data: Bytes) -> List[Section] {
  var result: List[Section] = []
  let table = u(data, 40, 8)
  let count = u(data, 60, 2)
  if table <= 0 or count <= 0 or u(data, 58, 2) != 64 or table + count * 64 > data.len() { return result }
  var names = b""
  let names_index = u(data, 62, 2)
  if names_index > 0 and names_index < count {
    let origin = table + names_index * 64
    let offset = u(data, origin + 24, 8)
    let size = u(data, origin + 32, 8)
    if offset >= 0 and size >= 0 and offset + size <= data.len() { names = data.slice(offset, length: size) }
  }
  for index in range(count) {
    let at = table + index * 64
    result += [Section(
      name: section_name(names, u(data, at, 4)),
      kind: u(data, at + 4, 4),
      flags: u(data, at + 8, 8),
      address: u(data, at + 16, 8),
      offset: u(data, at + 24, 8),
      size: u(data, at + 32, 8),
    )]
  }
  result
}

# Whether the dynamic section asks for immediate binding: DT_BIND_NOW, or DF_BIND_NOW / DF_1_NOW in the flag words.
pure binds_now(data: Bytes, sh: List[Section]) -> Bool {
  for section in sh {
    if section.kind != SHT_DYNAMIC or section.offset < 0 or section.size < 0 or section.offset + section.size > data.len() { continue }
    var at = section.offset
    while at + 16 <= section.offset + section.size {
      let tag = u(data, at, 8)
      let value = u(data, at + 8, 8)
      if tag == DT_NULL { break }
      if tag == DT_BIND_NOW { return true }
      if tag == DT_FLAGS and value.word_and(DF_BIND_NOW) != 0 { return true }
      if tag == DT_FLAGS_1 and value.word_and(DF_1_NOW) != 0 { return true }
      at += 16
    }
  }
  false
}

# The writable sections the loader makes read-only after relocation: the donor's is_relro set. .got.plt is in it
# only when the link binds now; .tdata is the thread template, which is part of the region like the donor's.
pure made_read_only(name: Str, now: Bool) -> Bool {
  if name == ".data.rel.ro" or name.starts_with(".data.rel.ro.") { return true }
  if name == ".copyrel.rel.ro" or name == ".dynamic" or name == ".got" or name == ".toc" { return true }
  if name == ".openbsd.randomdata" or name == ".init_array" or name == ".fini_array" or name == ".preinit_array" { return true }
  if name == ".tdata" or name.starts_with(".tdata.") { return true }
  now and name == ".got.plt"
}

# The hardening a loader enforces: RELRO coverage, BIND_NOW, and the static PIE relocation table. The stack and
# load-segment rules are in segment_problems.
pure hardening_problems(data: Bytes, expect_relro: Bool) -> List[Str] {
  var problems: List[Str] = []
  let kind = u(data, 16, 2)
  let sh = sections(data)
  let now = expect_relro and binds_now(data, sh)
  let table = u(data, 32, 8)
  let count = u(data, 56, 2)
  var has_dynamic = false
  var has_interp = false
  var relros: List[Load] = []
  var max_align = 4096
  for index in range(count) {
    let at = table + index * 56
    let segment = u(data, at, 4)
    let load = Load(flags: u(data, at + 4, 4), offset: u(data, at + 8, 8), address: u(data, at + 16, 8), file_size: u(data, at + 32, 8), memory_size: u(data, at + 40, 8), align: u(data, at + 48, 8))
    if segment == PT_DYNAMIC { has_dynamic = true }
    if segment == PT_INTERP { has_interp = true }
    if segment == PT_GNU_RELRO { relros += [load] }
    if segment == PT_LOAD and load.align > max_align { max_align = load.align }
  }
  let entry = u(data, 24, 8)
  if kind == 3 and has_dynamic and !has_interp and entry != 0 {
    var relas = 0
    for section in sh {
      if section.name == ".rela.dyn" and section.size > 0 { relas += 1 }
    }
    if relas == 0 { problems += ["static PIE has no .rela.dyn relocation table"] }
  }
  var eligible: List[Section] = []
  for section in sh {
    if section.size <= 0 or section.flags.word_and(SHF_ALLOC) == 0 or section.flags.word_and(SHF_WRITE) == 0 { continue }
    if made_read_only(section.name, now) { eligible += [section] }
  }
  if eligible.is_empty() { return problems }
  if relros.is_empty() {
    if expect_relro {
      let names = [section.name for section in eligible]
      problems += [f"no PT_GNU_RELRO for the sections made read-only after relocation: {names.join(" ")}"]
    }
    return problems
  }
  if relros.len() > 1 { problems += ["more than one PT_GNU_RELRO"] }
  let relro = relros[0]
  if relro.memory_size <= 0 { problems += ["PT_GNU_RELRO has no memory size"] }
  if relro.memory_size < relro.file_size { problems += ["PT_GNU_RELRO file size exceeds its memory size"] }
  if relro.flags.word_and(PF_W) != 0 or relro.flags.word_and(PF_X) != 0 { problems += ["PT_GNU_RELRO is not read-only"] }
  let end = relro.address + relro.memory_size
  for section in eligible {
    if section.address < relro.address { problems += [f"PT_GNU_RELRO starts after {section.name}"] }
    if section.address + section.size > end { problems += [f"PT_GNU_RELRO does not cover {section.name}"] }
  }
  let page = max_align
  if page >= 4096 and page.word_and(page - 1) == 0 and end % page != 0 { problems += [f"PT_GNU_RELRO ends at {end}, not on a {page}-byte page boundary"] }
  var covered = false
  for index in range(count) {
    let at = table + index * 56
    if u(data, at, 4) != PT_LOAD { continue }
    let load_address = u(data, at + 16, 8)
    let load_end = load_address + u(data, at + 40, 8)
    if load_address <= relro.address and end <= load_end { covered = true }
  }
  if !covered { problems += ["PT_GNU_RELRO is not covered by a load segment"] }
  var real_end = 0
  for section in eligible {
    if section.kind != SHT_NOBITS and section.address + section.size > real_end { real_end = section.address + section.size }
  }
  var padding: List[Section] = []
  for section in sh {
    if section.name == ".relro_padding" { padding += [section] }
  }
  if padding.is_empty() {
    if end > real_end { problems += ["no .relro_padding for the zero-filled tail of PT_GNU_RELRO"] }
  } else {
    let pad = padding[0]
    if pad.kind != SHT_NOBITS { problems += [".relro_padding is not SHT_NOBITS"] }
    if pad.address != real_end { problems += [f".relro_padding starts at {pad.address}, not at the end of the relro sections {real_end}"] }
    if pad.address + pad.size != end { problems += [f".relro_padding ends at {pad.address + pad.size}, not at the end of PT_GNU_RELRO {end}"] }
  }
  problems
}

let image = fp"{args[0]}".read_bytes()?
var expect_relro = true
for argument in args[1..] {
  if argument == "--no-relro" { expect_relro = false }
}
var problems: List[Str] = []
if image.len() < 64 or !image.starts_with(b"\x7fELF\x02\x01\x01") {
  problems = ["not an ELF64 little-endian file"]
} else if u(image, 16, 2) == 2 or u(image, 16, 2) == 3 {
  problems = segment_problems(image) + section_problems(image) + hardening_problems(image, expect_relro)
} else if u(image, 16, 2) == 1 {
  problems = section_problems(image)
} else {
  problems = [f"file type {u(image, 16, 2)}"]
}
for problem in problems { eprint f"verify: {args[0]}: {problem}" }
exit 1 if !problems.is_empty()
