##! The `.note.gnu.property` section: merges the ISA properties of the inputs and applies the hardening options.

use src.contracts.abi
use src.contracts.linker
use src.contracts.object
use src.contracts.request
use src.elf.gnu_note
use src.elf.shared as elfshared

## The name of the note section, which src/layout/arrange.xsh finds to cover with PT_GNU_PROPERTY.
export const SECTION = ".note.gnu.property"

const WORD_SIZE = 8

const X86_UINT32_AND_LO = 3221225474
const X86_UINT32_AND_HI = 3221258239
const X86_UINT32_OR_LO = 3221258240
const X86_UINT32_OR_HI = 3221291007
const X86_UINT32_OR_AND_LO = 3221291008
const X86_UINT32_OR_AND_HI = 3221323775

const X86_FEATURE_1_AND = 3221225474
const X86_FEATURE_1_IBT = 1
const X86_FEATURE_1_SHSTK = 2
const X86_ISA_1_NEEDED = 3221258242

const AARCH64_FEATURE_1_AND = 3221225472
const AARCH64_FEATURE_1_BTI = 1
const AARCH64_FEATURE_1_PAC = 2
const AARCH64_FEATURE_1_GCS = 4
const UINT32 = 4294967295
const WITHOUT_GCS = 4294967291

## One property: the GNU property type and its 32-bit value.
export type Entry = {key: Int, value: Int}

## One line a report prints and whether it is a warning rather than an error.
export type Diagnostic = {message: Str, warning: Bool}

## A link with the input notes discarded, the merged note as a part, and the report lines the options ask for.
export type Built = {objects: List[object.Object], part: linker.Part, diagnostics: List[Diagnostic], entries: List[Entry] = []}

pure word(value: Int) -> Bytes {
  match bytes.pack_le(value, 4) {
    Ok(packed) => packed
    Err(_) => b"\0\0\0\0"
  }
}

# Adds a property to a file's list, combining a repeated type into the earlier value.
pure add(entries: List[Entry], key: Int, value: Int) -> List[Entry] {
  var found = false
  var result: List[Entry] = []
  for entry in entries {
    if entry.key == key {
      result += [Entry(key: key, value: entry.value.word_or(value))]
      found = true
    } else {
      result += [entry]
    }
  }
  if !found { result += [Entry(key: key, value: value)] }
  result
}

pure clear(entries: List[Entry], key: Int, mask: Int) -> List[Entry] {
  var result: List[Entry] = []
  for entry in entries {
    if entry.key == key {
      result += [Entry(key: entry.key, value: entry.value.word_and(mask))]
    } else {
      result += [entry]
    }
  }
  result
}

pure file_entries(unit: object.Object) -> List[Entry] {
  var found: List[Entry] = []
  for section in unit.sections {
    if section.name != SECTION { continue }
    for entry in gnu_note.entries(section.data) { found = add(found, entry.key, entry.value) }
  }
  found
}

pure get_value(entries: List[Entry], key: Int) -> Int {
  for entry in entries {
    if entry.key == key { return entry.value }
  }
  0
}

pure has_key(entries: List[Entry], key: Int) -> Bool {
  for entry in entries {
    if entry.key == key { return true }
  }
  false
}

pure every_file(files: List[List[Entry]], key: Int) -> Bool {
  for entries in files {
    if !has_key(entries, key) { return false }
  }
  true
}

pure fold_key(key: Int, files: List[List[Entry]], machine: request.Machine) -> Int? {
  match machine {
    request.Amd64 => {
      if key >= X86_UINT32_AND_LO and key <= X86_UINT32_AND_HI {
        var value = UINT32
        for entries in files { value = value.word_and(get_value(entries, key)) }
        return value
      }
      if key >= X86_UINT32_OR_LO and key <= X86_UINT32_OR_HI {
        var value = 0
        for entries in files { value = value.word_or(get_value(entries, key)) }
        return value
      }
      if key >= X86_UINT32_OR_AND_LO and key <= X86_UINT32_OR_AND_HI {
        if !every_file(files, key) { return null }
        var value = 0
        for entries in files { value = value.word_or(get_value(entries, key)) }
        return value
      }
      null
    }
    request.Arm64 => {
      if key == AARCH64_FEATURE_1_AND {
        var value = UINT32
        for entries in files { value = value.word_and(get_value(entries, key)) }
        return value
      }
      null
    }
  }
}

pure insert_key(keys: List[Int], key: Int) -> List[Int] {
  if key in keys { return keys }
  var result: List[Int] = []
  var placed = false
  for item in keys {
    if !placed and key < item {
      result += [key]
      placed = true
    }
    result += [item]
  }
  if !placed { result += [key] }
  result
}

pure sort_entries(entries: List[Entry]) -> List[Entry] {
  var sorted: List[Entry] = []
  for entry in entries {
    var result: List[Entry] = []
    var placed = false
    for item in sorted {
      if !placed and entry.key < item.key {
        result += [entry]
        placed = true
      }
      result += [item]
    }
    if !placed { result += [entry] }
    sorted = result
  }
  sorted
}

## The AArch64 feature bits in folded properties.
export pure arm64_features(entries: List[Entry]) -> Int {
  get_value(entries, AARCH64_FEATURE_1_AND)
}

## Whether folded properties mark the output for ARM64 branch target identification.
export pure arm64_bti(entries: List[Entry]) -> Bool {
  get_value(entries, AARCH64_FEATURE_1_AND).word_and(AARCH64_FEATURE_1_BTI) != 0
}

## The merged properties of the objects after the options act on them, ordered by type and without zero values.
export pure folded(objects: List[object.Object], machine: request.Machine, wanted: request.Request) -> List[Entry] {
  let files = [file_entries(unit) for unit in objects]
  var keys: List[Int] = []
  for entries in files {
    for entry in entries { keys = insert_key(keys, entry.key) }
  }
  var entries: List[Entry] = []
  for key in keys {
    let value = fold_key(key, files, machine)
    if let found = value { entries += [Entry(key: key, value: found)] }
  }
  match machine {
    request.Amd64 => {
      if wanted.z_ibt { entries = add(entries, X86_FEATURE_1_AND, X86_FEATURE_1_IBT) }
      if wanted.z_shstk { entries = add(entries, X86_FEATURE_1_AND, X86_FEATURE_1_SHSTK) }
      if wanted.z_x86_64_isa_level != 0 { entries = add(entries, X86_ISA_1_NEEDED, wanted.z_x86_64_isa_level) }
    }
    request.Arm64 => {
      if wanted.z_force_bti { entries = add(entries, AARCH64_FEATURE_1_AND, AARCH64_FEATURE_1_BTI) }
      if wanted.z_pac_plt { entries = add(entries, AARCH64_FEATURE_1_AND, AARCH64_FEATURE_1_PAC) }
      match wanted.z_gcs {
        request.GcsNever => entries = clear(entries, AARCH64_FEATURE_1_AND, WITHOUT_GCS)
        request.GcsAlways => entries = add(entries, AARCH64_FEATURE_1_AND, AARCH64_FEATURE_1_GCS)
        request.GcsImplicit => ()
      }
    }
  }
  sort_entries([entry for entry in entries if entry.value != 0])
}

pure note_part(entries: List[Entry]) -> linker.Part {
  if entries.is_empty() { return linker.Part(sections: [], symbols: [], relocations: []) }
  var pieces: List[Bytes] = [word(4), word(16 * entries.len()), word(gnu_note.NT_GNU_PROPERTY_TYPE_0), b"GNU\0"]
  for entry in entries {
    pieces += [word(entry.key), word(4), word(entry.value), b"\0\0\0\0"]
  }
  let data = bytes.concat(pieces)
  let note = object.Section(name: SECTION, kind: abi.SHT_NOTE, flags: abi.SHF_ALLOC, align: WORD_SIZE, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)
  linker.Part(sections: [note], symbols: [], relocations: [[]])
}

## The output note, or a part with no sections when no property survives.
export pure part(objects: List[object.Object], machine: request.Machine, wanted: request.Request) -> linker.Part {
  note_part(folded(objects, machine, wanted))
}

## Merges the inputs' property notes into one note and discards the inputs' copies.
export pure construct(objects: List[object.Object], machine: request.Machine, wanted: request.Request, libraries: List[elfshared.Library] = []) -> Built {
  let diagnostics = report(objects, machine, wanted, libraries)
  let merged = folded(objects, machine, wanted)
  var rewritten: List[object.Object] = []
  for unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    for index, section in unit.sections {
      if section.name == SECTION {
        sections[index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
        if index < relocations.len() { relocations[index] = object.empty_relocations() }
      }
    }
    rewritten += [{...unit, sections: sections, relocations: relocations}]
  }
  Built(objects: rewritten, part: note_part(merged), diagnostics: diagnostics, entries: merged)
}

pure label(kind: request.ReportKind) -> Str {
  if kind == request.ReportWarning { "warning" } else { "error" }
}

pure line(name: Str, option: Str, kind: request.ReportKind, property: Str) -> Diagnostic {
  Diagnostic(message: f"{name}: {option}={label(kind)}: missing GNU_PROPERTY_{property}", warning: kind == request.ReportWarning)
}

## The lines `-z cet-report`, `-z bti-report`, `-z gcs-report` and `-z gcs-report-dynamic` print for the inputs.
export pure report(objects: List[object.Object], machine: request.Machine, wanted: request.Request, libraries: List[elfshared.Library] = []) -> List[Diagnostic] {
  var found: List[Diagnostic] = []
  if wanted.z_cet_report != request.ReportNone {
    for unit in objects {
      let features = get_value(file_entries(unit), X86_FEATURE_1_AND)
      if features.word_and(X86_FEATURE_1_IBT) == 0 { found += [line(unit.name, "-cet-report", wanted.z_cet_report, "X86_FEATURE_1_IBT")] }
      if features.word_and(X86_FEATURE_1_SHSTK) == 0 { found += [line(unit.name, "-cet-report", wanted.z_cet_report, "X86_FEATURE_1_SHSTK")] }
    }
  }
  match machine {
    request.Arm64 => {
      let bti = wanted.z_bti_report ?? (if wanted.z_force_bti { request.ReportWarning } else { request.ReportNone })
      let gcs = wanted.z_gcs_report ?? (if wanted.z_gcs == request.GcsAlways { request.ReportWarning } else { request.ReportNone })
      if bti != request.ReportNone or gcs != request.ReportNone {
        for unit in objects {
          let features = get_value(file_entries(unit), AARCH64_FEATURE_1_AND)
          if bti != request.ReportNone and features.word_and(AARCH64_FEATURE_1_BTI) == 0 {
            found += [line(unit.name, "-z bti-report", bti, "AARCH64_FEATURE_1_BTI")]
          }
          if gcs != request.ReportNone and features.word_and(AARCH64_FEATURE_1_GCS) == 0 {
            found += [line(unit.name, "-z gcs-report", gcs, "AARCH64_FEATURE_1_GCS")]
          }
        }
      }
    }
    request.Amd64 => ()
  }
  let dynamic = wanted.z_gcs_report_dynamic ?? (if wanted.z_gcs == request.GcsAlways { request.ReportWarning } else { request.ReportNone })
  if machine is request.Arm64 and dynamic != request.ReportNone {
    for library in libraries {
      var features = 0
      for entry in library.properties {
        if entry.key == AARCH64_FEATURE_1_AND { features = features.word_or(entry.value) }
      }
      if features.word_and(AARCH64_FEATURE_1_GCS) == 0 {
        found += [line(library.name, "-z gcs-report-dynamic", dynamic, "AARCH64_FEATURE_1_GCS")]
      }
    }
  }
  found
}
