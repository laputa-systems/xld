##! Combines objects into one relocatable object, as `-r` does. There are no segments, addresses or entry point.
##!
##! Input sections with the same name, type and flags are concatenated in input order, each at its own alignment.
##! Members of a section group keep an output section of their own, and COMDAT groups with a signature seen before are
##! dropped. Relocations are kept with their offsets, symbol indices and, for section symbols, addends adjusted.
##! The symbol table lists the null symbol, one section symbol per output section, each object's local symbols, then
##! the global symbols in order of first appearance. Common symbols stay common.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.request
use src.emit.compressed
use src.emit.digest
use src.emit.pack
use src.emit.strtab
use src.linker.buildid
use src.linker.packagemeta

const HEADER_SIZE = 64
const SECTION_HEADER_SIZE = 64
const SYMBOL_SIZE = 24
const RELA_SIZE = 24
# Section indices from SHN_LORESERVE up are reserved, and the count must stay below them.
const MOST_SECTIONS = 65279
const LARGEST = 9223372036854775807
const SHF_INFO_LINK = 64
const SHF_LINK_ORDER = 128
const SHT_LLVM_ADDRSIG = 1879002115
const SHT_X86_64_UNWIND = 1879048193
const GRP_COMDAT = 1

# What a global name is so far, from the weakest to the strongest: nothing defines it, a common symbol, a weak or a strong definition.
const UNDEFINED = 0
const COMMON = 1
const WEAK_DEFINITION = 2
const STRONG_DEFINITION = 3

# A group that stays: the group section of an object, and what the reader found in it.
type Kept = {object: Int, section: Int, group: object.Group}

# What the objects drop or group. dead[o][i]: section i of object o does not reach the output. member_of[o][i]: the
# index in `kept` of the group that holds it, or -1.
type Survey = {dead: List[List[Bool]], member_of: List[List[Int]], kept: List[Kept]}

# Where an input section lands: output section out (-1 for none) at offset.
type Spot = {out: Int, offset: Int}

# One output section. Its input sections are pieces[out] in the Placed.
type Out = {name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, link: Int, size: Int}

type Piece = {object: Int, section: Int, offset: Int}

type Placed = {outs: List[Out], pieces: List[List[Piece]], spots: List[List[Spot]]}

# One symbol table entry before its name is put in the string table.
type Entry = {name: Str, info: Int, other: Int, shndx: Int, value: Int, size: Int}

# The output symbol each input symbol becomes (-1 when it has none), and the amount a relocation against it adds to its addend.
type Locals = {entries: List[Entry], index: List[List[Int]], shift: List[List[Int]]}

type Global = {name: Str, bind: Int, kind: Int, visibility: Int, state: Int, shndx: Int, value: Int, size: Int, all_weak: Bool, owner: Str}

# first is the output symbol index of entries[0], just past the null symbol, the section symbols and the locals.
type Globals = {entries: List[Global], index: Map[Int], first: Int}

# One section of the output file after the null section. NOBITS sections have no data.
type Final = {name: Str, kind: Int, flags: Int, align: Int, link: Int, info: Int, entry_size: Int, size: Int, data: Bytes}

type Header = {name: Int, kind: Int, flags: Int, offset: Int, size: Int, link: Int, info: Int, align: Int, entry_size: Int}

pure aligned(value: Int, align: Int) -> Int {
  (value + align - 1) / align * align
}

pure limit_error(limit: Str, what: Str) -> failure.LinkError {
  failure.LinkError.Limit(limit: limit, message: f"{what}: exceeds the {limit} limit")
}

# Finds the groups to keep and the sections that go with the ones that do not.
pure survey(objects: List[object.Object]) -> Result[Survey, failure.LinkError] {
  var dead = [[false for _ in unit.sections] for unit in objects]
  var member_of = [[-1 for _ in unit.sections] for unit in objects]
  var kept: List[Kept] = []
  var seen: Map[Bool] = {}
  for owner, unit in objects {
    var at: List[Int] = []
    for index, section in unit.sections {
      if section.kind == abi.SHT_GROUP { at += [index] }
    }
    if at.len() != unit.groups.len() { return Err(failure.malformed(unit.name, "the group sections do not match the groups read")) }
    for number, group in unit.groups {
      if group.comdat and !group.signature.starts_with("wm4.") {
        if group.signature in seen {
          dead[owner][at[number]] = true
          for member in group.members { dead[owner][member] = true }
          continue
        }
        seen[group.signature] = true
      }
      for member in group.members {
        if member_of[owner][member] != -1 { return Err(failure.unsupported(f"{unit.name}: a section in two groups")) }
        member_of[owner][member] = kept.len()
      }
      kept += [Kept(object: owner, section: at[number], group: group)]
    }
  }
  Ok(Survey(dead: dead, member_of: member_of, kept: kept))
}

# Whether the output makes its own sections for the input section instead of copying it.
pure regenerated(unit: object.Object, index: Int) -> Result[Bool, failure.LinkError] {
  let section = unit.sections[index]
  if index == 0 or section.kind in [abi.SHT_NULL, abi.SHT_SYMTAB, abi.SHT_SYMTAB_SHNDX, abi.SHT_RELA, abi.SHT_GROUP, SHT_LLVM_ADDRSIG] { return Ok(true) }
  if section.kind == abi.SHT_STRTAB {
    if section.name in [".strtab", ".shstrtab"] { return Ok(true) }
    return Err(failure.unsupported(f"{unit.name}: string table {section.name}"))
  }
  Ok(false)
}

pure output_kind(machine: request.Machine, kind: Int) -> Int {
  if machine == request.Amd64 and kind == SHT_X86_64_UNWIND { return abi.SHT_PROGBITS }
  kind
}

# Gives every live input section its place in an output section.
pure place_sections(objects: List[object.Object], found: Survey, machine: request.Machine, limits: request.Limits) -> Result[Placed, failure.LinkError] {
  var outs: List[Out] = []
  var pieces: List[List[Piece]] = []
  var by_key: Map[Int] = {}
  var spots = [[Spot(out: -1, offset: 0) for _ in unit.sections] for unit in objects]
  for owner, unit in objects {
    # Sections that name another section by sh_link come second, so that the one they name is placed.
    for round in range(2) {
      for index, section in unit.sections {
        if found.dead[owner][index] or regenerated(unit, index)? { continue }
        let ordered = section.flags.word_and(SHF_LINK_ORDER) != 0
        if ordered != (round == 1) { continue }
        var target = 0
        if ordered {
          if section.link <= 0 or section.link >= unit.sections.len() { return Err(failure.malformed(unit.name, f"section {index} is linked to section {section.link}")) }
          let linked = spots[owner][section.link]
          if linked.out < 0 { return Err(failure.unsupported(f"{unit.name}: {section.name} is linked to a section that is not in the output")) }
          target = linked.out + 1
        } else if section.link != 0 {
          return Err(failure.unsupported(f"{unit.name}: {section.name} with sh_link"))
        }
        if section.align > limits.output_bytes { return Err(limit_error("output_bytes", f"{unit.name}: {section.name} alignment")) }
        let grouped = found.member_of[owner][index] >= 0
        let plain = if section.flags.word_and(abi.SHF_GROUP) != 0 { section.flags - abi.SHF_GROUP } else { section.flags }
        let kind = output_kind(machine, section.kind)
        let entry_size = if section.flags.word_and(abi.SHF_MERGE) != 0 { section.entry_size } else { 0 }
        let key = if grouped { f"g|{owner}|{index}" } else { f"{kind}|{plain}|{entry_size}|{target}|{section.name}" }
        var number = by_key.get(key) ?? -1
        if number < 0 {
          number = outs.len()
          by_key[key] = number
          outs += [Out(name: section.name, kind: kind, flags: if grouped { plain + abi.SHF_GROUP } else { plain }, align: 1, entry_size: entry_size, link: target, size: 0)]
          pieces += [[]]
        }
        let out = outs[number]
        let start = aligned(out.size, section.align)
        if section.size > limits.output_bytes - start { return Err(limit_error("output_bytes", f"{unit.name}: {section.name}")) }
        outs[number] = {...out, align: if section.align > out.align { section.align } else { out.align }, size: start + section.size}
        pieces[number] += [Piece(object: owner, section: index, offset: start)]
        spots[owner][index] = Spot(out: number, offset: start)
      }
    }
  }
  Ok(Placed(outs: outs, pieces: pieces, spots: spots))
}

pure shifted(unit: object.Object, symbol: object.Symbol, offset: Int) -> Result[Int, failure.LinkError] {
  if symbol.value < 0 or symbol.value > LARGEST - offset { return Err(failure.malformed(unit.name, f"symbol {symbol.name} has value {symbol.value}")) }
  Ok(symbol.value + offset)
}

# A local symbol that stays, or null when its section is not in the output.
pure local_entry(unit: object.Object, spots: List[Spot], symbol: object.Symbol, shift: Int) -> Result[Entry?, failure.LinkError] {
  let info = abi.STB_LOCAL * 16 + symbol.kind
  match symbol.place {
    object.InSection(section) => {
      # A group signature symbol names its group section, which the output regenerates.
      if unit.sections[section].kind == abi.SHT_GROUP {
        return Ok(Entry(name: symbol.name, info: info, other: symbol.visibility, shndx: abi.SHN_ABS, value: symbol.value, size: symbol.size))
      }
      let spot = spots[section]
      if spot.out < 0 { return Ok(null) }
      Ok(Entry(name: symbol.name, info: info, other: symbol.visibility, shndx: shift + spot.out + 1, value: shifted(unit, symbol, spot.offset)?, size: symbol.size))
    }
    object.Absolute => Ok(Entry(name: symbol.name, info: info, other: symbol.visibility, shndx: abi.SHN_ABS, value: symbol.value, size: symbol.size))
    object.Undefined => Ok(Entry(name: symbol.name, info: info, other: symbol.visibility, shndx: abi.SHN_UNDEF, value: 0, size: 0))
    object.Common => Err(failure.malformed(unit.name, f"local common symbol {symbol.name}"))
    else => Err(failure.unsupported(f"{unit.name}: symbol {symbol.name} placed by a pass"))
  }
}

# The local symbols. Output symbol 0 is null and 1..N are the section symbols, so the first local symbol is N + 1.
pure local_symbols(objects: List[object.Object], placed: Placed, lead: Int) -> Result[Locals, failure.LinkError] {
  var entries: List[Entry] = []
  var index: List[List[Int]] = []
  var shift: List[List[Int]] = []
  let base = 1 + lead + placed.outs.len()
  for owner, unit in objects {
    var map = [-1 for _ in unit.symbols]
    var adjust = [0 for _ in unit.symbols]
    if !unit.symbols.is_empty() { map[0] = 0 }
    for number in range(1, unit.first_global) {
      let symbol = unit.symbols[number]
      if symbol.kind == abi.STT_SECTION {
        match symbol.place {
          object.InSection(section) => {
            let spot = placed.spots[owner][section]
            if spot.out >= 0 {
              map[number] = lead + spot.out + 1
              adjust[number] = spot.offset
            }
          }
          else => {}
        }
        continue
      }
      let entry = local_entry(unit, placed.spots[owner], symbol, lead)?
      if entry != null {
        map[number] = base + entries.len()
        entries += [entry]
      }
    }
    index += [map]
    shift += [adjust]
  }
  Ok(Locals(entries: entries, index: index, shift: shift))
}

pure definition_state(symbol: object.Symbol) -> Int {
  if symbol.bind == abi.STB_WEAK { WEAK_DEFINITION } else { STRONG_DEFINITION }
}

# The global a symbol reference or definition adds to: what it makes the name, with its section and value in the output.
pure incoming(unit: object.Object, spots: List[Spot], symbol: object.Symbol, shift: Int) -> Result[Global, failure.LinkError] {
  let empty = Global(name: symbol.name, bind: symbol.bind, kind: symbol.kind, visibility: symbol.visibility, state: UNDEFINED, shndx: abi.SHN_UNDEF, value: 0, size: 0, all_weak: symbol.bind == abi.STB_WEAK, owner: unit.name)
  match symbol.place {
    object.Undefined => Ok(empty)
    object.Common => Ok({...empty, state: COMMON, shndx: abi.SHN_COMMON, value: symbol.value, size: symbol.size})
    object.Absolute => Ok({...empty, state: definition_state(symbol), shndx: abi.SHN_ABS, value: symbol.value, size: symbol.size})
    object.InSection(section) => {
      let spot = spots[section]
      # A definition in a section the output drops is a reference to the definition that was kept.
      if spot.out < 0 { return Ok(empty) }
      Ok({...empty, state: definition_state(symbol), shndx: shift + spot.out + 1, value: shifted(unit, symbol, spot.offset)?, size: symbol.size})
    }
    else => Err(failure.unsupported(f"{unit.name}: symbol {symbol.name} placed by a pass"))
  }
}

pure strictest(first: Int, second: Int) -> Int {
  if first == 0 { return second }
  if second == 0 { return first }
  if first < second { first } else { second }
}

pure merged(known: Global, wanted: Global) -> Result[Global, failure.LinkError] {
  let visibility = strictest(known.visibility, wanted.visibility)
  let weak = known.all_weak and wanted.all_weak
  if known.state == STRONG_DEFINITION and wanted.state == STRONG_DEFINITION {
    return Err(failure.LinkError.Duplicate(symbol: known.name, first: known.owner, second: wanted.owner, message: f"duplicate symbol: {known.name}: defined in {known.owner} and {wanted.owner}"))
  }
  if known.state == COMMON and wanted.state == COMMON {
    let size = if wanted.size > known.size { wanted.size } else { known.size }
    let align = if wanted.value > known.value { wanted.value } else { known.value }
    return Ok({...known, visibility: visibility, all_weak: weak, size: size, value: align})
  }
  if wanted.state > known.state { return Ok({...wanted, kind: if wanted.kind == 0 { known.kind } else { wanted.kind }, visibility: visibility, all_weak: weak}) }
  Ok({...known, kind: if known.kind == 0 { wanted.kind } else { known.kind }, visibility: visibility, all_weak: weak})
}

pure global_symbols(objects: List[object.Object], placed: Placed, first: Int, shift: Int) -> Result[Globals, failure.LinkError] {
  var entries: List[Global] = []
  var index: Map[Int] = {}
  for owner, unit in objects {
    for number in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[number]
      let wanted = incoming(unit, placed.spots[owner], symbol, shift)?
      let at = index.get(symbol.name) ?? -1
      if at < 0 {
        index[symbol.name] = entries.len()
        entries += [wanted]
      } else {
        entries[at] = merged(entries[at], wanted)?
      }
    }
  }
  Ok(Globals(entries: entries, index: index, first: first))
}

pure global_entry(item: Global) -> Entry {
  let bind = if item.state == UNDEFINED and !item.all_weak { abi.STB_GLOBAL } else { item.bind }
  Entry(name: item.name, info: bind * 16 + item.kind, other: item.visibility, shndx: item.shndx, value: item.value, size: item.size)
}

pure synthetic(section: object.Section) -> Final {
  Final(name: section.name, kind: section.kind, flags: section.flags, align: section.align, link: 0, info: 0, entry_size: 0, size: section.size, data: section.data)
}

# The file offset of the first synthetic section with the wanted name.
pure prefix_offset(sections: List[Final], want: Str) -> Int {
  var cursor = HEADER_SIZE
  for section in sections {
    let start = aligned(cursor, section.align)
    if section.name == want { return start }
    if section.kind != abi.SHT_NOBITS { cursor = start + section.data.len() }
  }
  -1
}

pure encode_symbol(entry: Entry, strings: strtab.Table) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(strtab.offset(strings, entry.name), 4)?, pack.field(entry.info, 1)?, pack.field(entry.other, 1)?, pack.field(entry.shndx, 2)?,
    pack.word(entry.value), pack.field(entry.size, 8)?,
  ]))
}

# The output symbol that input symbol number of object owner becomes, and what a relocation against it adds to its addend.
pure symbol_of(objects: List[object.Object], locals: Locals, globals: Globals, owner: Int, number: Int) -> Result[Spot, failure.LinkError] {
  let unit = objects[owner]
  if number >= unit.first_global {
    let at = globals.index.get(unit.symbols[number].name) ?? -1
    return Ok(Spot(out: globals.first + at, offset: 0))
  }
  let mapped = locals.index[owner][number]
  if mapped < 0 {
    return Err(failure.unsupported(f"{unit.name}: a relocation against {unit.symbols[number].name} in a section the output drops (for example a duplicate COMDAT group)"))
  }
  Ok(Spot(out: mapped, offset: locals.shift[owner][number]))
}

# The relocation entries of one output section, or null when it has none.
pure relocation_data(objects: List[object.Object], pieces: List[Piece], locals: Locals, globals: Globals) -> Result[Bytes?, failure.LinkError] {
  var parts: List[Bytes] = []
  for piece in pieces {
    for entry in objects[piece.object].relocations[piece.section] {
      let target = symbol_of(objects, locals, globals, piece.object, entry.symbol)?
      if entry.offset > LARGEST - piece.offset or entry.addend > LARGEST - target.offset {
        return Err(failure.LinkError.Overflow(input: objects[piece.object].name, section: objects[piece.object].sections[piece.section].name, offset: entry.offset, message: f"{objects[piece.object].name}: relocation offset or addend overflows"))
      }
      let addend = match bytes.pack_signed(entry.addend + target.offset, width: 8, endian: "little") {
        Ok(packed) => packed
        Err(_) => { return Err(failure.LinkError.Limit(limit: "field", message: "a relocation addend does not fit in 8 bytes")) }
      }
      parts += [pack.field(entry.offset + piece.offset, 8)?, pack.field(entry.kind, 4)?, pack.field(target.out, 4)?, addend]
    }
  }
  if parts.is_empty() { return Ok(null) }
  Ok(bytes.concat(parts))
}

pure content(objects: List[object.Object], out: Out, pieces: List[Piece]) -> Result[Bytes, failure.LinkError] {
  if out.kind == abi.SHT_NOBITS { return Ok(b"") }
  var parts: List[Bytes] = []
  var cursor = 0
  for piece in pieces {
    if piece.offset > cursor { parts += [pack.padding(piece.offset - cursor)?] }
    let data = objects[piece.object].sections[piece.section].data
    parts += [data]
    cursor = piece.offset + data.len()
  }
  Ok(bytes.concat(parts))
}

pure encode_header(header: Header) -> Result[Bytes, failure.LinkError] {
  Ok(bytes.concat([
    pack.field(header.name, 4)?, pack.field(header.kind, 4)?, pack.field(header.flags, 8)?, pack.field(0, 8)?, pack.field(header.offset, 8)?, pack.field(header.size, 8)?,
    pack.field(header.link, 4)?, pack.field(header.info, 4)?, pack.field(header.align, 8)?, pack.field(header.entry_size, 8)?,
  ]))
}

# Lays out the file: header, sections in order each at its alignment, .shstrtab, then the section header table.
pure write(machine: request.Machine, sections: List[Final], limits: request.Limits) -> Result[Bytes, failure.LinkError] {
  let code = match machine {
    request.Amd64 => 62
    request.Arm64 => 183
  }
  let strings = strtab.build([section.name for section in sections] + [".shstrtab"])
  let all = sections + [Final(name: ".shstrtab", kind: abi.SHT_STRTAB, flags: 0, align: 1, link: 0, info: 0, entry_size: 0, size: strings.data.len(), data: strings.data)]
  let count = all.len() + 1
  if count > MOST_SECTIONS { return Err(failure.unsupported(f"{count} output sections, more than {MOST_SECTIONS}")) }
  var headers = [Header(name: 0, kind: abi.SHT_NULL, flags: 0, offset: 0, size: 0, link: 0, info: 0, align: 0, entry_size: 0)]
  var parts: List[Bytes] = []
  var cursor = HEADER_SIZE
  for section in all {
    let start = aligned(cursor, section.align)
    headers += [Header(name: strtab.offset(strings, section.name), kind: section.kind, flags: section.flags, offset: start, size: section.size, link: section.link, info: section.info, align: section.align, entry_size: section.entry_size)]
    if section.kind == abi.SHT_NOBITS { continue }
    parts += [pack.padding(start - cursor)?, section.data]
    cursor = start + section.data.len()
    if cursor > limits.output_bytes { return Err(limit_error("output_bytes", "the output")) }
  }
  let table = aligned(cursor, 8)
  parts += [pack.padding(table - cursor)?]
  for header in headers { parts += [encode_header(header)?] }
  let file_header = bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    pack.field(1, 2)?, pack.field(code, 2)?, pack.field(1, 4)?, pack.field(0, 8)?, pack.field(0, 8)?, pack.field(table, 8)?, pack.field(0, 4)?,
    pack.field(HEADER_SIZE, 2)?, pack.field(0, 2)?, pack.field(0, 2)?, pack.field(SECTION_HEADER_SIZE, 2)?, pack.field(count, 2)?, pack.field(count - 1, 2)?,
  ])
  Ok(bytes.concat([file_header] + parts))
}

## Combines objects that are all for machine into the bytes of one relocatable object, with the build-id and package
## metadata notes the options ask for. The same objects give the same bytes; only `uuid` reads random.
export pure combine(objects: List[object.Object], machine: request.Machine, limits: request.Limits, compression: request.DebugCompression = request.DebugPlain, build_id: request.BuildId = request.NoId, package_metadata: Bytes? = null, random: Bytes = b"") -> Result[Bytes, failure.LinkError] {
  let found = survey(objects)?
  let placed = place_sections(objects, found, machine, limits)?
  # The synthetic notes lead the file: the build id first, then the package metadata.
  var prefix: List[Final] = []
  for section in buildid.part(build_id).sections { prefix += [synthetic(section)] }
  for section in packagemeta.part(package_metadata).sections { prefix += [synthetic(section)] }
  let shift = prefix.len()
  let locals = local_symbols(objects, placed, shift)?
  let globals = global_symbols(objects, placed, 1 + shift + placed.outs.len() + locals.entries.len(), shift)?
  let count = placed.outs.len()

  # Content sections are shift+1..shift+count, then the relocation sections, the groups, .symtab and .strtab.
  var relocations: List[Bytes?] = []
  var relocation_index = [0 for _ in placed.outs]
  var relocated = 0
  for number in range(count) {
    let data = relocation_data(objects, placed.pieces[number], locals, globals)?
    relocations += [data]
    if data != null {
      relocated += 1
      relocation_index[number] = shift + count + relocated
    }
  }
  var groups: List[Kept] = []
  var group_members: List[List[Int]] = []
  for item in found.kept {
    var members: List[Int] = []
    for member in item.group.members {
      let spot = placed.spots[item.object][member]
      if spot.out < 0 { continue }
      members += [shift + spot.out + 1]
      if relocation_index[spot.out] != 0 { members += [relocation_index[spot.out]] }
    }
    if members.is_empty() { continue }
    groups += [item]
    group_members += [members]
  }
  let symtab_index = shift + count + relocated + groups.len() + 1

  var sections: List[Final] = []
  sections += prefix
  for number, out in placed.outs {
    let data = content(objects, out, placed.pieces[number])?
    var flags = out.flags
    var align = out.align
    var size = out.size
    var final_data = data
    if compressed.eligible(compression, out.name, out.kind, out.flags, out.size) {
      let squeezed = compressed.encode(compression, data, out.align, out.flags)?
      if squeezed != null {
        final_data = squeezed
        flags = compressed.compressed_flags(flags)
        align = 1
        size = final_data.len()
      }
    }
    sections += [Final(name: out.name, kind: out.kind, flags: flags, align: align, link: out.link, info: 0, entry_size: out.entry_size, size: size, data: final_data)]
  }
  for number, out in placed.outs {
    let data = relocations[number]
    if data == null { continue }
    let flags = SHF_INFO_LINK + (if out.flags.word_and(abi.SHF_GROUP) != 0 { abi.SHF_GROUP } else { 0 })
    sections += [Final(name: f".rela{out.name}", kind: abi.SHT_RELA, flags: flags, align: 8, link: symtab_index, info: shift + number + 1, entry_size: RELA_SIZE, size: data.len(), data: data)]
  }
  for number, item in groups {
    let signature = symbol_of(objects, locals, globals, item.object, objects[item.object].sections[item.section].info)?
    var words = [pack.field(if item.group.comdat { GRP_COMDAT } else { 0 }, 4)?]
    for member in group_members[number] { words += [pack.field(member, 4)?] }
    let data = bytes.concat(words)
    sections += [Final(name: ".group", kind: abi.SHT_GROUP, flags: 0, align: 4, link: symtab_index, info: signature.out, entry_size: 4, size: data.len(), data: data)]
  }

  var entries = [Entry(name: "", info: 0, other: 0, shndx: abi.SHN_UNDEF, value: 0, size: 0)]
  for number in range(shift) {
    entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, other: 0, shndx: number + 1, value: 0, size: 0)]
  }
  for number, out in placed.outs {
    entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, other: 0, shndx: shift + number + 1, value: 0, size: 0)]
  }
  entries += locals.entries
  let first_global = entries.len()
  for item in globals.entries { entries += [global_entry(item)] }
  if entries.len() > limits.symbols { return Err(limit_error("symbols", "the output")) }
  let strings = strtab.build([entry.name for entry in entries])
  var table: List[Bytes] = []
  for entry in entries { table += [encode_symbol(entry, strings)?] }
  let symtab = bytes.concat(table)
  sections += [Final(name: ".symtab", kind: abi.SHT_SYMTAB, flags: 0, align: 8, link: symtab_index + 1, info: first_global, entry_size: SYMBOL_SIZE, size: symtab.len(), data: symtab)]
  sections += [Final(name: ".strtab", kind: abi.SHT_STRTAB, flags: 0, align: 1, link: 0, info: 0, entry_size: 0, size: strings.data.len(), data: strings.data)]
  let image = write(machine, sections, limits)?
  if build_id == request.NoId { return Ok(image) }
  match build_id {
    request.Hex(_) => Ok(image)
    else => {
      let start = prefix_offset(prefix, buildid.SECTION)
      if start < 0 { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note was not laid out")) }
      digest.place(image, start + buildid.HEADER_SIZE, digest.note_bytes(build_id, image, random)?)
    }
  }
}
