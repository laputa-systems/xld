# Checks that a linked ELF image is one a loader can trust. Shares no code with src, so it can judge it.
# Usage: xsh verify.xsh -- FILE. Exit 1 lists every violated rule.

type Load = {flags: Int, offset: Int, address: Int, file_size: Int, memory_size: Int, align: Int}

const PF_X = 1
const PF_W = 2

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

let image = fp"{args[0]}".read_bytes()?
var problems: List[Str] = []
if image.len() < 64 or !image.starts_with(b"\x7fELF\x02\x01\x01") {
  problems = ["not an ELF64 little-endian file"]
} else if u(image, 16, 2) == 2 or u(image, 16, 2) == 3 {
  problems = segment_problems(image) + section_problems(image)
} else if u(image, 16, 2) == 1 {
  problems = section_problems(image)
} else {
  problems = [f"file type {u(image, 16, 2)}"]
}
for problem in problems { eprint f"verify: {args[0]}: {problem}" }
exit 1 if !problems.is_empty()
