##! Reads the debug units and GNU public names of the input objects, consuming the pubnames sections.
##! Donor: mold elf/gdb_index.rs prepare_inputs, read_debug_units, read_pubnames, dedup_names.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.debug.dwarf
use src.debug.reader
use src.debug.words as w
use src.debug.xxh3

## One GNU pubnames or pubtypes contribution.
export type PubnamesInput = {contents: Bytes, relocations: List[reader.Reloc]}

## One input file's debug information and public names, after its pubnames sections are consumed.
export type InputFile = {index: Int, name: Str, has_info: Bool, debug_info: List[dwarf.DebugInfoInput], pubnames: List[PubnamesInput], type_sections: dwarf.TypeUnitSections}

## The objects with pubnames consumed and the files the index reads.
export type Collected = {objects: List[object.Object], files: List[InputFile]}

## A compilation unit read from an input contribution.
export type Compunit = {offset: Int, size: Int, file: Int, shndx: Int, names: List[dwarf.NameRecord]}

## A type unit read from an input contribution. Its type DIE offset stays unit-relative.
export type Typeunit = {offset: Int, type_die_offset: Int, signature: Int, file: Int, shndx: Int, names: List[dwarf.NameRecord]}

## The units read from every file and whether any input carries `.debug_info`.
export type Units = {cus: List[Compunit], tus: List[Typeunit], has_info: Bool}

type FileUnits = {cus: List[Compunit], tus: List[Typeunit]}

const DEDUP_MUL = 2654435769

pure public_name(name: Bytes, kind: Int) -> dwarf.NameRecord {
  dwarf.name_record(xxh3.of(name), kind, name)
}

pure read_relocations(unit: object.Object, section_index: Int) -> List[reader.Reloc] {
  var found: List[reader.Reloc] = []
  let table = unit.relocations[section_index]
  let offsets = table.offsets
  let symbols = table.symbols
  let addends = table.addends
  let symbol_table = unit.symbols
  for index in range(object.relocation_count(table)) {
    let symbol_index = symbols[index]
    let target = object.symbol_in_section(symbol_table, symbol_index)
    if target != null and (target ?? 0) > 0 and (target ?? 0) < unit.sections.len() {
      found += [reader.Reloc(offset: offsets[index], shndx: target ?? 0, value: w.add(symbol_table.values[symbol_index], addends[index]))]
    }
  }
  found |> sort-by .offset
}

pure power_of_two(value: Int) -> Int {
  var size = 1
  while size < value { size = size * 2 }
  size
}

## The units and public names the link's debug information carries. `.debug_gnu_pubnames` and
## `.debug_gnu_pubtypes` are consumed from the returned objects; `.debug_types` is refused.
export pure scan(objects: List[object.Object]) -> Result[Collected, failure.LinkError] {
  var updated: List[object.Object] = []
  var files: List[InputFile] = []
  for object_index, unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    var pubnames_at: Int? = null
    var pubtypes_at: Int? = null
    var info_indices: List[Int] = []
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL { continue }
      if section.name == ".debug_types" {
        return Err(failure.LinkError.Usage(message: f"{unit.name}: mold's --gdb-index is not compatible with .debug_types; to fix this error, remove -fdebug-types-section and recompile"))
      }
      if section.name == ".debug_gnu_pubnames" {
        pubnames_at = section_index
        sections[section_index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
        relocations[section_index] = object.empty_relocations()
      } else if section.name == ".debug_gnu_pubtypes" {
        pubtypes_at = section_index
        sections[section_index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
        relocations[section_index] = object.empty_relocations()
      }
      if section.name == ".debug_info" and section.flags.word_and(abi.SHF_ALLOC) == 0 {
        info_indices += [section_index]
      }
    }
    updated += [{...unit, sections: sections, relocations: relocations}]

    var pub_inputs: List[PubnamesInput] = []
    if pubnames_at != null {
      let at = pubnames_at ?? 0
      pub_inputs += [PubnamesInput(contents: unit.sections[at].data, relocations: read_relocations(unit, at))]
    }
    if pubtypes_at != null {
      let at = pubtypes_at ?? 0
      pub_inputs += [PubnamesInput(contents: unit.sections[at].data, relocations: read_relocations(unit, at))]
    }

    var info_inputs: List[dwarf.DebugInfoInput] = []
    var has_type_units = false
    for section_index in info_indices {
      let contents = unit.sections[section_index].data
      let carries_type = dwarf.has_type_unit(contents)?
      var entries: List[reader.Reloc] = []
      if carries_type {
        has_type_units = true
        entries = read_relocations(unit, section_index)
      }
      info_inputs += [dwarf.DebugInfoInput(shndx: section_index, contents: contents, relocations: entries)]
    }

    var type_sections = dwarf.TypeUnitSections(abbrev: b"", str: b"", str_offsets: b"", str_offsets_relocations: [])
    if has_type_units {
      var abbrev = b""
      var strings = b""
      var str_offsets = b""
      var str_offsets_relocations: List[reader.Reloc] = []
      for section_index, section in unit.sections {
        if section.kind == abi.SHT_NULL { continue }
        if section.name == ".debug_abbrev" {
          abbrev = section.data
        } else if section.name == ".debug_str" {
          strings = section.data
        } else if section.name == ".debug_str_offsets" {
          str_offsets = section.data
          str_offsets_relocations = read_relocations(unit, section_index)
        }
      }
      type_sections = dwarf.TypeUnitSections(abbrev: abbrev, str: strings, str_offsets: str_offsets, str_offsets_relocations: str_offsets_relocations)
    }

    if !info_inputs.is_empty() or !pub_inputs.is_empty() {
      files += [InputFile(index: object_index, name: unit.name, has_info: !info_inputs.is_empty(), debug_info: info_inputs, pubnames: pub_inputs, type_sections: type_sections)]
    }
  }
  Ok(Collected(objects: updated, files: files))
}

pure read_debug_units(file: InputFile) -> Result[FileUnits, failure.LinkError] {
  var cus: List[Compunit] = []
  var tus: List[Typeunit] = []
  for input in file.debug_info {
    var pos = 0
    while pos < input.contents.len() {
      let hdr = dwarf.parse_unit_header(input.contents, pos)?
      if hdr.unit_type == 1 or hdr.unit_type == 3 or hdr.unit_type == 4 or hdr.unit_type == 5 {
        cus += [Compunit(offset: pos, size: hdr.size, file: file.index, shndx: input.shndx, names: [])]
      } else if hdr.unit_type == 2 or hdr.unit_type == 6 {
        var names: List[dwarf.NameRecord] = []
        if hdr.unit_type == 2 {
          let found = dwarf.read_type_name(file.type_sections, input, pos, hdr)?
          if found != null {
            let record = found ?? dwarf.name_record(0, 0, b"")
            names += [record]
          }
        }
        tus += [Typeunit(offset: pos, type_die_offset: hdr.type_die_offset, signature: hdr.signature, file: file.index, shndx: input.shndx, names: names)]
      } else {
        return Err(failure.LinkError.Usage(message: f"--gdb-index: unknown unit type: {w.hex(hdr.unit_type)}"))
      }
      pos = dwarf.advance_unit(pos, hdr.size, input.contents.len())?
    }
  }
  Ok(FileUnits(cus: cus, tus: tus))
}

pure find_cu(cus: List[Compunit], shndx: Int, offset: Int) -> Int {
  var low = 0
  var high = cus.len()
  while low < high {
    let middle = (low + high) / 2
    let cu = cus[middle]
    if cu.shndx < shndx or (cu.shndx == shndx and cu.offset < offset) { low = middle + 1 } else { high = middle }
  }
  if low < cus.len() and cus[low].shndx == shndx and cus[low].offset == offset { low } else { -1 }
}

pure find_tu(tus: List[Typeunit], shndx: Int, offset: Int) -> Int {
  var low = 0
  var high = tus.len()
  while low < high {
    let middle = (low + high) / 2
    let tu = tus[middle]
    if tu.shndx < shndx or (tu.shndx == shndx and tu.offset < offset) { low = middle + 1 } else { high = middle }
  }
  if low < tus.len() and tus[low].shndx == shndx and tus[low].offset == offset { low } else { -1 }
}

pure read_pubnames(name: Str, inputs: List[PubnamesInput], units: FileUnits) -> Result[FileUnits, failure.LinkError] {
  var cus = units.cus
  var tus = units.tus
  for input in inputs {
    let contents = input.contents
    var pos = 0
    while pos < contents.len() {
      let size_step = reader.uint(contents, pos, 4)?
      var at = size_step.next
      var offset_size = 4
      var set_size = size_step.value + 4
      if size_step.value == 4294967295 {
        let big = reader.uint(contents, at, 8)?
        at = big.next
        offset_size = 8
        set_size = w.add(big.value, 12)
      }
      let version = reader.uint(contents, at, 2)?
      at = version.next
      let field_start = at
      let info_offset = reader.uint(contents, at, offset_size)?
      at = info_offset.next
      let field_end = at
      let info_size = reader.uint(contents, at, offset_size)?
      at = info_size.next
      let found = reader.find_relocation(input.relocations, field_start, field_end)
      if found == null {
        return Err(failure.LinkError.Usage(message: f"{name}: corrupted debug_info_offset"))
      }
      let reloc = found ?? reader.Reloc(offset: 0, shndx: 0, value: 0)
      var end = contents.len() + 1
      if set_size >= 0 and set_size <= contents.len() - pos { end = pos + set_size }
      var records: List[dwarf.NameRecord] = []
      var rpos = at
      while rpos < end {
        let offset_step = reader.uint(contents, rpos, offset_size)?
        rpos = offset_step.next
        if offset_step.value == 0 { break }
        let kind = reader.uint(contents, rpos, 1)?
        rpos = kind.next
        let text = reader.cstr(contents, rpos)?
        rpos = text.next
        records += [public_name(text.data, kind.value)]
      }
      let cu_at = find_cu(cus, reloc.shndx, reloc.value)
      if cu_at >= 0 {
        let target = cus[cu_at]
        cus[cu_at] = Compunit(offset: target.offset, size: target.size, file: target.file, shndx: target.shndx, names: target.names + records)
      } else {
        let tu_at = find_tu(tus, reloc.shndx, reloc.value)
        if tu_at >= 0 {
          let target = tus[tu_at]
          tus[tu_at] = Typeunit(offset: target.offset, type_die_offset: target.type_die_offset, signature: target.signature, file: target.file, shndx: target.shndx, names: target.names + records)
        } else {
          return Err(failure.LinkError.Usage(message: f"{name}: corrupted debug_info_offset"))
        }
      }
      if end <= pos { break }
      pos = end
    }
  }
  Ok(FileUnits(cus: cus, tus: tus))
}

pure dedup_names(names: List[dwarf.NameRecord]) -> List[dwarf.NameRecord] {
  if names.len() < 2 { return names }
  let capacity = power_of_two(names.len() * 2)
  let mask = capacity - 1
  var buckets = [-1 for _ in range(capacity)]
  var kept: List[dwarf.NameRecord] = []
  for record in names {
    let mixed = record.hash.word_xor(record.kind * DEDUP_MUL)
    var at = mixed.word_and(mask)
    var duplicate = false
    while buckets[at] != -1 {
      let other = kept[buckets[at]]
      if other.hash == record.hash and other.kind == record.kind and other.name == record.name {
        duplicate = true
        break
      }
      at = (at + 1).word_and(mask)
    }
    if duplicate { continue }
    buckets[at] = kept.len()
    kept += [record]
  }
  kept
}

## Reads every file's units and public names, then removes duplicates from each unit's names.
export pure read_units(files: List[InputFile]) -> Result[Units, failure.LinkError] {
  var cus: List[Compunit] = []
  var tus: List[Typeunit] = []
  var has_info = false
  for file in files {
    if file.has_info { has_info = true }
    let raw = read_debug_units(file)?
    let with_names = read_pubnames(file.name, file.pubnames, raw)?
    for cu in with_names.cus {
      cus += [{...cu, names: dedup_names(cu.names)}]
    }
    for tu in with_names.tus {
      tus += [{...tu, names: dedup_names(tu.names)}]
    }
  }
  Ok(Units(cus: cus, tus: tus, has_info: has_info))
}
