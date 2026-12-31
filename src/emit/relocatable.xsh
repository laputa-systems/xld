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
use src.layout.names
use src.layout.placement
use src.version.names as symnames

const HEADER_SIZE = 64
const SECTION_HEADER_SIZE = 64
const SYMBOL_SIZE = 24
const RELA_SIZE = 24
const LARGEST = 9223372036854775807
const SHF_INFO_LINK = 64
const SHF_LINK_ORDER = 128
const SHT_LLVM_ADDRSIG = 1879002115
const SHT_X86_64_UNWIND = 1879048193
const GRP_COMDAT = 1
const ZERO_WORD = b"\x00\x00\x00\x00\x00\x00\x00\x00"
const STT_NOTYPE = 0
const STT_OBJECT = 1

# What a global name is so far, from the weakest to the strongest: nothing defines it, a common symbol, a weak or a strong definition.
const UNDEFINED = 0
const COMMON = 1
const WEAK_DEFINITION = 2
const STRONG_DEFINITION = 3

# A group that stays: the group section of an object, and what the reader found in it.
type Kept = {object: Int, section: Int, group: object.Group}

# What the objects drop or group. dead[starts[o] + i]: section i of object o does not reach the output.
# member_of[starts[o] + i]: the index in `kept` of the group that holds it, or -1.
type Survey = {dead: List[Bool], member_of: List[Int], kept: List[Kept], starts: List[Int]}

# Where an input section lands: output section out (-1 for none) at offset.
type Spot = {out: Int, offset: Int}

# One output section. Its input sections are pieces[out] in the Placed.
type Out = {name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, link: Int, size: Int}

type Piece = {object: Int, section: Int, offset: Int}

type Placed = {outs: List[Out], pieces: List[List[Piece]], spots: List[Spot], starts: List[Int]}

# One symbol table entry before its name is put in the string table.
type Entry = {name: Str, info: Int, other: Int, shndx: Int, value: Int, size: Int, section: Bool}

# The output symbol each input symbol becomes (-1 when it has none), and the amount a relocation against it adds to its addend.
type Locals = {entries: List[Entry], index: List[Int], shift: List[Int], starts: List[Int]}

type Global = {name: Str, display: Str, bind: Int, kind: Int, visibility: Int, state: Int, shndx: Int, value: Int, size: Int, section: Bool, all_weak: Bool, owner: Str}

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
  var dead: List[Bool] = []
  var member_of: List[Int] = []
  var starts: List[Int] = []
  for unit in objects {
    starts += [dead.len()]
    for _ in unit.sections {
      dead += [false]
      member_of += [-1]
    }
  }
  var kept: List[Kept] = []
  var seen: Map[Bool] = {}
  for owner, unit in objects {
    let base = starts[owner]
    var at: List[Int] = []
    for index, section in unit.sections {
      if section.kind == abi.SHT_GROUP { at += [index] }
    }
    if at.len() != unit.groups.len() { return Err(failure.malformed(unit.name, "the group sections do not match the groups read")) }
    for number, group in unit.groups {
      # GCC -g3 puts each header's macro data in a COMDAT group named wm4.*; keeping every copy lets
      # the macro references outside the groups keep their target.
      if group.comdat and !group.signature.starts_with("wm4.") {
        if group.signature in seen {
          dead[base + at[number]] = true
          for member in group.members { dead[base + member] = true }
          continue
        }
        seen[group.signature] = true
      }
      for member in group.members {
        if member_of[base + member] != -1 { return Err(failure.unsupported(f"{unit.name}: a section in two groups")) }
        member_of[base + member] = kept.len()
      }
      kept += [Kept(object: owner, section: at[number], group: group)]
    }
  }
  Ok(Survey(dead: dead, member_of: member_of, kept: kept, starts: starts))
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

pure relocatable_name(name: Str, kind: Int, grouped: Bool, merge_sections: Bool, prepared: placement.Prepared) -> Str {
  if grouped or !merge_sections or name.starts_with(".gnu.linkonce.") { return name }
  names.output_name(name, kind, false, prepared)
}

# Gives every live input section its place in an output section.
pure place_sections(objects: List[object.Object], found: Survey, machine: request.Machine, limits: request.Limits, merge_sections: Bool, prepared: placement.Prepared) -> Result[Placed, failure.LinkError] {
  var outs: List[Out] = []
  var pieces: List[List[Piece]] = []
  var by_key: Map[Int] = {}
  var spots: List[Spot] = []
  for unit in objects {
    for _ in unit.sections { spots += [Spot(out: -1, offset: 0)] }
  }
  let starts = found.starts
  for owner, unit in objects {
    let base = starts[owner]
    # Sections that name another section by sh_link come second, so that the one they name is placed.
    for round in range(2) {
      for index, section in unit.sections {
        if found.dead[base + index] or regenerated(unit, index)? { continue }
        let ordered = section.flags.word_and(SHF_LINK_ORDER) != 0
        if ordered != (round == 1) { continue }
        var target = 0
        if ordered {
          if section.link <= 0 or section.link >= unit.sections.len() { return Err(failure.malformed(unit.name, f"section {index} is linked to section {section.link}")) }
          let linked = spots[base + section.link]
          if linked.out < 0 { return Err(failure.unsupported(f"{unit.name}: {section.name} is linked to a section that is not in the output")) }
          target = linked.out + 1
        } else if section.link != 0 {
          return Err(failure.unsupported(f"{unit.name}: {section.name} with sh_link"))
        }
        if section.align > limits.output_bytes { return Err(limit_error("output_bytes", f"{unit.name}: {section.name} alignment")) }
        let grouped = found.member_of[base + index] >= 0
        let plain = if section.flags.word_and(abi.SHF_GROUP) != 0 { section.flags - abi.SHF_GROUP } else { section.flags }
        let kind = output_kind(machine, section.kind)
        let entry_size = if section.flags.word_and(abi.SHF_MERGE) != 0 { section.entry_size } else { 0 }
        let out_name = relocatable_name(section.name, kind, grouped, merge_sections, prepared)
        let key = if grouped { f"g|{owner}|{index}" } else { f"{kind}|{plain}|{entry_size}|{target}|{out_name}" }
        var number = by_key.get(key) ?? -1
        if number < 0 {
          number = outs.len()
          by_key[key] = number
          outs += [Out(name: out_name, kind: kind, flags: if grouped { plain + abi.SHF_GROUP } else { plain }, align: 1, entry_size: entry_size, link: target, size: 0)]
          pieces += [[]]
        }
        let out = outs[number]
        let start = aligned(out.size, section.align)
        if section.size > limits.output_bytes - start { return Err(limit_error("output_bytes", f"{unit.name}: {section.name}")) }
        outs[number] = {...out, align: if section.align > out.align { section.align } else { out.align }, size: start + section.size}
        pieces[number] += [Piece(object: owner, section: index, offset: start)]
        spots[base + index] = Spot(out: number, offset: start)
      }
    }
  }
  Ok(Placed(outs: outs, pieces: pieces, spots: spots, starts: starts))
}

pure shifted(unit: object.Object, name: Str, value: Int, offset: Int) -> Result[Int, failure.LinkError] {
  if value < 0 or value > LARGEST - offset { return Err(failure.malformed(unit.name, f"symbol {name} has value {value}")) }
  Ok(value + offset)
}

# The local symbols. Output symbol 0 is null and 1..N are the section symbols, so the first local symbol is N + 1.
pure local_symbols(objects: List[object.Object], placed: Placed, lead: Int) -> Result[Locals, failure.LinkError] {
  var entries: List[Entry] = []
  var index: List[Int] = []
  var shift: List[Int] = []
  var starts: List[Int] = []
  let base = 1 + lead + placed.outs.len()
  let spots = placed.spots
  let spot_starts = placed.starts
  for owner, unit in objects {
    let row_start = index.len()
    starts += [row_start]
    let table = unit.symbols
    let symbol_count = object.symbol_count(table)
    index += [-1 for _ in range(symbol_count)]
    shift += [0 for _ in range(symbol_count)]
    if symbol_count > 0 { index[row_start] = 0 }
    let limit = if unit.first_global < symbol_count { unit.first_global } else { symbol_count }
    let stop = if limit < 1 { 1 } else { limit }
    for number in range(1, stop) {
      let name = table.names[number]
      let kind = object.symbol_kind(table, number)
      let visibility = object.symbol_visibility(table, number)
      let tag = object.symbol_place_tag(table, number)
      let value = table.values[number]
      let size = table.sizes[number]
      if kind == abi.STT_SECTION {
        if tag == object.PLACE_IN_SECTION {
          let section = table.sections[number]
          let spot = spots[spot_starts[owner] + section]
          if spot.out >= 0 {
            index[row_start + number] = lead + spot.out + 1
            shift[row_start + number] = spot.offset
          }
        } else if tag == object.PLACE_IN_OBJECT {
          let other = table.sections[number]
          let subsections = table.subsections
          let section = if subsections != null { subsections[number] } else { -1 }
          let spot = spots[spot_starts[other] + section]
          if spot.out >= 0 {
            index[row_start + number] = lead + spot.out + 1
            shift[row_start + number] = spot.offset
          }
        } else if tag == object.PLACE_ABSOLUTE {
          let info = abi.STB_LOCAL * 16 + abi.STT_SECTION
          index[row_start + number] = base + entries.len()
          entries += [Entry(name: name, info: info, other: visibility, shndx: abi.SHN_ABS, value: value, size: size, section: false)]
        }
        continue
      }
      let info = abi.STB_LOCAL * 16 + kind
      var entry: Entry? = null
      if tag == object.PLACE_IN_SECTION {
        let section = table.sections[number]
        if unit.sections[section].kind == abi.SHT_GROUP {
          entry = Entry(name: name, info: info, other: visibility, shndx: abi.SHN_ABS, value: value, size: size, section: false)
        } else {
          let spot = spots[spot_starts[owner] + section]
          if spot.out >= 0 {
            entry = Entry(name: name, info: info, other: visibility, shndx: lead + spot.out + 1, value: shifted(unit, name, value, spot.offset)?, size: size, section: true)
          }
        }
      } else if tag == object.PLACE_IN_OBJECT {
        let other = table.sections[number]
        let subsections = table.subsections
        let section = if subsections != null { subsections[number] } else { -1 }
        let spot = spots[spot_starts[other] + section]
        if spot.out >= 0 {
          entry = Entry(name: name, info: info, other: visibility, shndx: lead + spot.out + 1, value: shifted(unit, name, value, spot.offset)?, size: size, section: true)
        }
      } else if tag == object.PLACE_ABSOLUTE {
        entry = Entry(name: name, info: info, other: visibility, shndx: abi.SHN_ABS, value: value, size: size, section: false)
      } else if tag == object.PLACE_UNDEFINED {
        entry = Entry(name: name, info: info, other: visibility, shndx: abi.SHN_UNDEF, value: 0, size: 0, section: false)
      } else if tag == object.PLACE_COMMON {
        return Err(failure.malformed(unit.name, f"local common symbol {name}"))
      } else {
        return Err(failure.unsupported(f"{unit.name}: symbol {name} placed by a pass"))
      }
      if let found = entry {
        index[row_start + number] = base + entries.len()
        entries += [found]
      }
    }
  }
  Ok(Locals(entries: entries, index: index, shift: shift, starts: starts))
}

pure definition_state(bind_code: Int) -> Int {
  if bind_code == abi.STB_WEAK { WEAK_DEFINITION } else { STRONG_DEFINITION }
}

pure kind_name(kind: Int) -> Str {
  if kind == abi.STT_TLS { return "STT_TLS" }
  if kind == STT_NOTYPE { return "STT_NOTYPE" }
  if kind == STT_OBJECT { return "STT_OBJECT" }
  if kind == abi.STT_FUNC { return "STT_FUNC" }
  f"STT_{kind}"
}

# Two undefined references to one name must agree on whether it is thread-local.
pure check_tls(objects: List[object.Object]) -> Result[Unit, failure.LinkError] {
  var defined: Map[Bool] = {}
  for unit in objects {
    let table = unit.symbols
    for number in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, number)
      if tag != object.PLACE_UNDEFINED { defined[symnames.symbol_key_at(table, number)] = true }
    }
  }
  var seen: Map[Bool] = {}
  var first_unit: Map[Str] = {}
  for unit in objects {
    let table = unit.symbols
    for number in range(unit.first_global, object.symbol_count(table)) {
      let tag = object.symbol_place_tag(table, number)
      if tag != object.PLACE_UNDEFINED { continue }
      let key = symnames.symbol_key_at(table, number)
      if key in defined { continue }
      let kind = object.symbol_kind(table, number)
      let tls = kind == abi.STT_TLS
      match seen.get(key) {
        Ok(previous) => {
          if previous != tls {
            let name = symnames.base(key)
            let first = first_unit.get(key) ?? ""
            let message = f"TLS attribute mismatch: {name}\n>>> referenced in {first} as {if previous { "STT_TLS" } else { "STT_NOTYPE" }}\n>>> referenced in {unit.name} as {kind_name(kind)}"
            return Err(failure.LinkError.Report(lines: [message]))
          }
        }
        Err(_) => {
          seen[key] = tls
          first_unit[key] = unit.name
        }
      }
    }
  }
  Ok(())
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
    return Err(failure.LinkError.Duplicate(symbol: known.display, first: known.owner, second: wanted.owner, message: f"duplicate symbol: {known.display}: defined in {known.owner} and {wanted.owner}"))
  }
  if known.state == COMMON and wanted.state == COMMON {
    let size = if wanted.size > known.size { wanted.size } else { known.size }
    let align = if wanted.value > known.value { wanted.value } else { known.value }
    return Ok({...known, visibility: visibility, all_weak: weak, size: size, value: align})
  }
  if wanted.state > known.state { return Ok({...wanted, kind: if wanted.kind == 0 { known.kind } else { wanted.kind }, visibility: visibility, all_weak: weak}) }
  let display = if known.state == UNDEFINED and wanted.state == UNDEFINED and known.display == known.name and wanted.display != wanted.name { wanted.display } else { known.display }
  Ok({...known, display: display, kind: if known.kind == 0 { wanted.kind } else { known.kind }, visibility: visibility, all_weak: weak})
}

pure global_symbols(objects: List[object.Object], placed: Placed, first: Int, lead: Int) -> Result[Globals, failure.LinkError] {
  var entries: List[Global] = []
  var index: Map[Int] = {}
  let spots = placed.spots
  let starts = placed.starts
  for owner, unit in objects {
    let base = starts[owner]
    let table = unit.symbols
    for number in range(unit.first_global, object.symbol_count(table)) {
      let key = symnames.symbol_key_at(table, number)
      let name = table.names[number]
      let value = table.values[number]
      let size = table.sizes[number]
      let bind_code = object.symbol_bind(table, number)
      let kind = object.symbol_kind(table, number)
      let visibility = object.symbol_visibility(table, number)
      let tag = object.symbol_place_tag(table, number)
      let empty = Global(name: key, display: symnames.raw_at(table, number), bind: bind_code, kind: kind, visibility: visibility, state: UNDEFINED, shndx: abi.SHN_UNDEF, value: 0, size: 0, section: false, all_weak: bind_code == abi.STB_WEAK, owner: unit.name)
      var wanted: Global = empty
      if tag == object.PLACE_UNDEFINED {
      } else if tag == object.PLACE_COMMON {
        wanted = {...empty, state: COMMON, shndx: abi.SHN_COMMON, value: value, size: size}
      } else if tag == object.PLACE_ABSOLUTE {
        wanted = {...empty, state: definition_state(bind_code), shndx: abi.SHN_ABS, value: value, size: size}
      } else if tag == object.PLACE_IN_SECTION {
        let section = table.sections[number]
        let spot = spots[base + section]
        if spot.out >= 0 {
          wanted = {...empty, state: definition_state(bind_code), shndx: lead + spot.out + 1, value: shifted(unit, name, value, spot.offset)?, size: size, section: true}
        }
      } else if tag == object.PLACE_IN_OBJECT {
        let other = table.sections[number]
        let subsections = table.subsections
        let section = if subsections != null { subsections[number] } else { -1 }
        let spot = spots[starts[other] + section]
        if spot.out >= 0 {
          wanted = {...empty, state: definition_state(bind_code), shndx: lead + spot.out + 1, value: shifted(unit, name, value, spot.offset)?, size: size, section: true}
        }
      } else {
        return Err(failure.unsupported(f"{unit.name}: symbol {name} placed by a pass"))
      }
      let at = index.get(key) ?? -1
      if at < 0 {
        index[key] = entries.len()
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
  Entry(name: item.display, info: bind * 16 + item.kind, other: item.visibility, shndx: item.shndx, value: item.value, size: item.size, section: item.section)
}

pure needs_xindex(entry: Entry) -> Bool {
  entry.section and entry.shndx >= abi.SHN_LORESERVE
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

pure symbol_words(entry: Entry, strings: strtab.Table) -> Result[List[Bytes], failure.LinkError] {
  let shndx = if needs_xindex(entry) { abi.SHN_XINDEX } else { entry.shndx }
  let head = strtab.offset(strings, entry.name).word_or(entry.info.word_shl(32)).word_or(entry.other.word_shl(40)).word_or(shndx.word_shl(48))
  let value = if entry.value == 0 { ZERO_WORD } else { pack.word(entry.value) }
  let size = if entry.size == 0 { ZERO_WORD } else { pack.word(entry.size) }
  Ok([pack.word(head), value, size])
}

# The output symbol that input symbol number of object owner becomes, and what a relocation against it adds to its addend.
pure symbol_of(objects: List[object.Object], locals: Locals, globals: Globals, owner: Int, number: Int) -> Result[Spot, failure.LinkError] {
  let unit = objects[owner]
  let name = unit.symbols.names[number]
  if number >= unit.first_global {
    let at = globals.index.get(symnames.symbol_key_at(unit.symbols, number)) ?? -1
    if at < 0 { return Err(failure.unsupported(f"{unit.name}: a relocation against {name}")) }
    return Ok(Spot(out: globals.first + at, offset: 0))
  }
  let row = locals.starts[owner] + number
  let mapped = locals.index[row]
  if mapped < 0 {
    return Err(failure.unsupported(f"{unit.name}: a relocation against {name} in a section the output drops (for example a duplicate COMDAT group)"))
  }
  Ok(Spot(out: mapped, offset: locals.shift[row]))
}

# The relocation entries of one output section, or null when it has none.
pure relocation_data(objects: List[object.Object], pieces: List[Piece], locals: Locals, globals: Globals) -> Result[Bytes?, failure.LinkError] {
  var parts: List[Bytes] = []
  let local_index = locals.index
  let local_shift = locals.shift
  let local_starts = locals.starts
  let global_index = globals.index
  let global_first = globals.first
  for piece in pieces {
    let unit = objects[piece.object]
    let table = unit.relocations[piece.section]
    let entry_offsets = table.offsets
    let entry_kinds = table.kinds
    let entry_symbols = table.symbols
    let entry_addends = table.addends
    let symbol_table = unit.symbols
    for entry_index in range(object.relocation_count(table)) {
      let offset = entry_offsets[entry_index]
      let kind = entry_kinds[entry_index]
      let symbol_index = entry_symbols[entry_index]
      let addend = entry_addends[entry_index]
      var target_out = 0
      var target_offset = 0
      if symbol_index >= unit.first_global {
        let at = global_index.get(symnames.symbol_key_at(symbol_table, symbol_index)) ?? -1
        if at < 0 { return Err(failure.unsupported(f"{unit.name}: a relocation against {symbol_table.names[symbol_index]}")) }
        target_out = global_first + at
      } else {
        let row = local_starts[piece.object] + symbol_index
        let mapped = local_index[row]
        if mapped < 0 {
          return Err(failure.unsupported(f"{unit.name}: a relocation against {symbol_table.names[symbol_index]} in a section the output drops (for example a duplicate COMDAT group)"))
        }
        target_out = mapped
        target_offset = local_shift[row]
      }
      if offset > LARGEST - piece.offset or addend > LARGEST - target_offset {
        return Err(failure.LinkError.Overflow(input: unit.name, section: unit.sections[piece.section].name, offset: offset, message: f"{unit.name}: relocation offset or addend overflows"))
      }
      let packed_addend = match bytes.pack_signed(addend + target_offset, width: 8, endian: "little") {
        Ok(packed) => packed
        Err(_) => { return Err(failure.LinkError.Limit(limit: "field", message: "a relocation addend does not fit in 8 bytes")) }
      }
      parts += [pack.field(offset + piece.offset, 8)?, pack.field(kind, 4)?, pack.field(target_out, 4)?, packed_addend]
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

pure header_words(header: Header) -> List[Bytes] {
  let name_kind = header.name.word_or(header.kind.word_shl(32))
  let link_info = header.link.word_or(header.info.word_shl(32))
  [
    pack.word(name_kind), pack.word(header.flags), ZERO_WORD, pack.word(header.offset), pack.word(header.size),
    pack.word(link_info), pack.word(header.align), pack.word(header.entry_size),
  ]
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
  let names_index = all.len()
  let extended_count = count >= abi.SHN_LORESERVE
  let extended_names = names_index >= abi.SHN_LORESERVE
  var headers = [Header(name: 0, kind: abi.SHT_NULL, flags: 0, offset: 0, size: if extended_count { count } else { 0 }, link: if extended_names { names_index } else { 0 }, info: 0, align: 0, entry_size: 0)]
  var parts: List[Bytes] = []
  var cursor = HEADER_SIZE
  for section in all {
    let start = aligned(cursor, section.align)
    headers += [Header(name: strtab.offset(strings, section.name), kind: section.kind, flags: section.flags, offset: start, size: section.size, link: section.link, info: section.info, align: section.align, entry_size: section.entry_size)]
    if section.kind == abi.SHT_NOBITS { continue }
    if start > cursor { parts += [pack.padding(start - cursor)?] }
    if section.data.len() > 0 { parts += [section.data] }
    cursor = start + section.data.len()
    if cursor > limits.output_bytes { return Err(limit_error("output_bytes", "the output")) }
  }
  let table = aligned(cursor, 8)
  if table > cursor { parts += [pack.padding(table - cursor)?] }
  for header in headers { parts += header_words(header) }
  let file_header = bytes.concat([
    b"\x7fELF\x02\x01\x01\0\0\0\0\0\0\0\0\0",
    pack.field(1, 2)?, pack.field(code, 2)?, pack.field(1, 4)?, pack.field(0, 8)?, pack.field(0, 8)?, pack.field(table, 8)?, pack.field(0, 4)?,
    pack.field(HEADER_SIZE, 2)?, pack.field(0, 2)?, pack.field(0, 2)?, pack.field(SECTION_HEADER_SIZE, 2)?, pack.field(if extended_count { 0 } else { count }, 2)?, pack.field(if extended_names { abi.SHN_XINDEX } else { names_index }, 2)?,
  ])
  Ok(bytes.concat([file_header] + parts))
}

## Combines objects that are all for machine into the bytes of one relocatable object. The same objects give the same bytes.
export pure combine(objects: List[object.Object], machine: request.Machine, limits: request.Limits, compression: request.DebugCompression = request.DebugPlain, build_id: request.BuildId = request.NoId, package_metadata: Bytes? = null, random: Bytes = b"", merge_sections: Bool = false, prepared: placement.Prepared? = null) -> Result[Bytes, failure.LinkError] {
  let layout_prepared = prepared ?? placement.Prepared()
  let found = survey(objects)?
  let placed = place_sections(objects, found, machine, limits, merge_sections, layout_prepared)?
  # The synthetic notes lead the file: the build id first, then the package metadata.
  var prefix: List[Final] = []
  for section in buildid.part(build_id).sections { prefix += [synthetic(section)] }
  for section in packagemeta.part(package_metadata).sections { prefix += [synthetic(section)] }
  let lead = prefix.len()
  let locals = local_symbols(objects, placed, lead)?
  check_tls(objects)?
  let globals = global_symbols(objects, placed, 1 + lead + placed.outs.len() + locals.entries.len(), lead)?
  let count = placed.outs.len()
  let spots = placed.spots
  let starts = placed.starts
  let outs = placed.outs
  let piece_rows = placed.pieces

  # Content sections are lead+1..lead+count, then the relocation sections, the groups, .symtab and .strtab.
  var relocations: List[Bytes?] = []
  var relocation_index = [0 for _ in outs]
  var relocated = 0
  for number in range(count) {
    let data = relocation_data(objects, piece_rows[number], locals, globals)?
    relocations += [data]
    if data != null {
      relocated += 1
      relocation_index[number] = lead + count + relocated
    }
  }
  var groups: List[Kept] = []
  var group_members: List[List[Int]] = []
  for item in found.kept {
    var members: List[Int] = []
    for member in item.group.members {
      let spot = spots[starts[item.object] + member]
      if spot.out < 0 { continue }
      members += [lead + spot.out + 1]
      if relocation_index[spot.out] != 0 { members += [relocation_index[spot.out]] }
    }
    if members.is_empty() { continue }
    groups += [item]
    group_members += [members]
  }
  let symtab_index = lead + count + relocated + groups.len() + 1

  var sections: List[Final] = []
  sections += prefix
  for number, out in outs {
    let data = content(objects, out, piece_rows[number])?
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
  for number, out in outs {
    let data = relocations[number]
    if data == null { continue }
    let flags = SHF_INFO_LINK + (if out.flags.word_and(abi.SHF_GROUP) != 0 { abi.SHF_GROUP } else { 0 })
    sections += [Final(name: f".rela{out.name}", kind: abi.SHT_RELA, flags: flags, align: 8, link: symtab_index, info: lead + number + 1, entry_size: RELA_SIZE, size: data.len(), data: data)]
  }
  for number, item in groups {
    let signature = symbol_of(objects, locals, globals, item.object, objects[item.object].sections[item.section].info)?
    var words = [pack.field(if item.group.comdat { GRP_COMDAT } else { 0 }, 4)?]
    for member in group_members[number] { words += [pack.field(member, 4)?] }
    let data = bytes.concat(words)
    sections += [Final(name: ".group", kind: abi.SHT_GROUP, flags: 0, align: 4, link: symtab_index, info: signature.out, entry_size: 4, size: data.len(), data: data)]
  }

  var entries = [Entry(name: "", info: 0, other: 0, shndx: abi.SHN_UNDEF, value: 0, size: 0, section: false)]
  for number in range(lead) {
    entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, other: 0, shndx: number + 1, value: 0, size: 0, section: true)]
  }
  for number, out in outs {
    entries += [Entry(name: "", info: abi.STB_LOCAL * 16 + abi.STT_SECTION, other: 0, shndx: lead + number + 1, value: 0, size: 0, section: true)]
  }
  entries += locals.entries
  let first_global = entries.len()
  for item in globals.entries { entries += [global_entry(item)] }
  if entries.len() > limits.symbols { return Err(limit_error("symbols", "the output")) }
  var produced_shndx = false
  for entry in entries {
    if needs_xindex(entry) { produced_shndx = true }
  }
  let strtab_index = symtab_index + (if produced_shndx { 2 } else { 1 })
  let strings = strtab.build([entry.name for entry in entries])
  var table: List[Bytes] = []
  for entry in entries { table += symbol_words(entry, strings)? }
  let symtab = bytes.concat(table)
  sections += [Final(name: ".symtab", kind: abi.SHT_SYMTAB, flags: 0, align: 8, link: strtab_index, info: first_global, entry_size: SYMBOL_SIZE, size: symtab.len(), data: symtab)]
  if produced_shndx {
    var words: List[Bytes] = []
    for entry in entries {
      let actual = if needs_xindex(entry) { entry.shndx } else { 0 }
      words += [pack.field(actual, 4)?]
    }
    let data = bytes.concat(words)
    sections += [Final(name: ".symtab_shndx", kind: abi.SHT_SYMTAB_SHNDX, flags: 0, align: 4, link: symtab_index, info: 0, entry_size: 4, size: data.len(), data: data)]
  }
  sections += [Final(name: ".strtab", kind: abi.SHT_STRTAB, flags: 0, align: 1, link: 0, info: 0, entry_size: 0, size: strings.data.len(), data: strings.data)]
  var image = write(machine, sections, limits)?
  if build_id == request.NoId { return Ok(image) }
  match build_id {
    request.Hex(_) => Ok(image)
    else => {
      let start = prefix_offset(prefix, buildid.SECTION)
      if start < 0 { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note was not laid out")) }
      let at = start + buildid.HEADER_SIZE
      let patch = digest.note_bytes(build_id, image, random)?
      if at < 0 or at + patch.len() > image.len() { return Err(failure.LinkError.Limit(limit: "build_id", message: "the build ID note is outside the output")) }
      image = bytes.with_bytes(image, at, patch) ?? image
      Ok(image)
    }
  }
}
