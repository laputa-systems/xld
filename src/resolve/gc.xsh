##! Section garbage collection (--gc-sections): a mark-and-sweep over sections, with relocations as edges.
##!
##! Only loaded sections are collected. A section that is not loaded is kept and its relocations are not followed, as
##! the donor does. A discarded section follows the rule in src/contracts/object.xsh. A relocation in `.eh_frame`
##! against a discarded section stays in place: the stage that splits `.eh_frame` into records drops that record.

use src.contracts.abi
use src.contracts.failure
use src.contracts.object
use src.contracts.plan
use src.contracts.request
use src.elf.fields
use src.linker.boundaries
use src.report.paths
use src.resolve.unresolved
use src.version.names as symnames

## The objects with their unreachable sections discarded, one `FILE:(SECTION)` line for each of them in input order, and
## the global names that the live sections still refer to or that are roots, for later stages to ignore dead references.
export type Collected = {objects: List[object.Object], removed: List[Str], marked: Map[Bool] = {}}

# One section of one object.
type Ref = {object: Int, section: Int}

# What `.eh_frame` contributes. Each CIE's relocation targets are roots. The targets of an FDE's relocations after the
# first (the function's) stay alive with the function's section, which `later` is keyed by as "OBJECT SECTION".
type Frames = {
  roots: List[Ref],
  later: Map[List[Ref]],
  root_names: List[Str],
  later_names: Map[List[Str]],
}

const EH_FRAME = ".eh_frame"
const KEPT_PREFIXES = [".ctors", ".dtors", ".init", ".fini"]
const START = "__start_"
const STOP = "__stop_"
const SHF_LINK_ORDER = 128
const PATCHABLE = "__patchable_function_entries"
const STV_INTERNAL = 1
const STV_HIDDEN = 2

pure is_loaded(section: object.Section) -> Bool {
  section.kind != abi.SHT_NULL and section.flags.word_and(abi.SHF_ALLOC) != 0
}

# Sections that run or are read by the loader or the runtime without anything referring to them.
pure is_root(section: object.Section) -> Bool {
  if section.flags.word_and(abi.SHF_GNU_RETAIN) != 0 { return true }
  if section.kind in [abi.SHT_NOTE, abi.SHT_INIT_ARRAY, abi.SHT_FINI_ARRAY, abi.SHT_PREINIT_ARRAY] { return true }
  for prefix in KEPT_PREFIXES {
    if section.name.starts_with(prefix) { return true }
  }
  false
}

# The section that symbol `index` of an object stands for once names are resolved, or null.
pure section_of(resolution: plan.Resolution, object_index: Int, index: Int) -> Ref? {
  let unit = resolution.objects[object_index]
  let table = unit.symbols
  var owner = object_index
  var target_table = table
  var target_index = index
  if index >= unit.first_global {
    if let Ok(site) = resolution.sites.get(symnames.symbol_key_at(table, index)) {
      owner = site.object
      target_table = resolution.objects[site.object].symbols
      target_index = site.symbol
    }
  }
  let tag = object.symbol_place_tag(target_table, target_index)
  if tag == object.PLACE_IN_SECTION {
    let section = target_table.sections[target_index]
    return Ref(object: owner, section: section)
  }
  if tag == object.PLACE_IN_OBJECT {
    let other = target_table.sections[target_index]
    if other >= resolution.objects.len() { return null }
    let subsections = target_table.subsections
    let section = if subsections != null { subsections[target_index] } else { -1 }
    return Ref(object: other, section: section)
  }
  null
}

# The sections named by __start_NAME or __stop_NAME that nothing defines.
pure bounded(resolution: plan.Resolution, named: Map[List[Ref]], object_index: Int, index: Int) -> List[Ref] {
  let unit = resolution.objects[object_index]
  let name = unit.symbols.names[index]
  if index < unit.first_global or name in resolution.sites { return [] }
  for prefix in [START, STOP] {
    if name.starts_with(prefix) { return named.get(name.byte_slice(prefix.byte_len())) ?? [] }
  }
  []
}

# Where each record of an .eh_frame section starts, and whether it is a CIE.
type Records = {starts: List[Int], cie: List[Bool], end: Int}

pure bindable(table: object.SymbolColumns, index: Int) -> Bool {
  let bind = object.symbol_bind(table, index)
  if bind != abi.STB_GLOBAL and bind != abi.STB_WEAK { return false }
  let visibility = object.symbol_visibility(table, index)
  visibility != STV_INTERNAL and visibility != STV_HIDDEN
}

# The code section a __patchable_function_entries table belongs to, when it names one through sh_link.
pure patchable_owner(unit: object.Object, index: Int) -> Int? {
  let section = unit.sections[index]
  if section.flags.word_and(SHF_LINK_ORDER) == 0 or section.name != PATCHABLE { return null }
  if section.link <= 0 or section.link >= unit.sections.len() { return null }
  section.link
}

pure records(unit: object.Object, section: object.Section) -> Result[Records, failure.LinkError] {
  var starts: List[Int] = []
  var cie: List[Bool] = []
  var at = 0
  while at + 4 <= section.data.len() {
    let length = fields.u32(unit.name, section.data, at)?
    if length == 0 { break }
    if length == 4294967295 { return Err(failure.unsupported(f"{unit.name}: 64-bit {EH_FRAME} record")) }
    if length < 4 or at + 4 + length > section.data.len() { return Err(failure.malformed(unit.name, f"{EH_FRAME} record at offset {at} lies outside the section")) }
    starts += [at]
    cie += [fields.u32(unit.name, section.data, at + 4)? == 0]
    at += 4 + length
  }
  Ok(Records(starts: starts, cie: cie, end: at))
}

# The record that holds offset: the last one that starts at or before it, or -1 outside every record.
pure record_at(found: Records, offset: Int) -> Int {
  if offset < 0 or offset >= found.end or found.starts.is_empty() { return -1 }
  var low = 0
  var high = found.starts.len()
  while high - low > 1 {
    let middle = (low + high) / 2
    if found.starts[middle] <= offset { low = middle } else { high = middle }
  }
  low
}

# Reads the relocations of one .eh_frame section into roots and per-function extras.
pure frames_of(resolution: plan.Resolution, object_index: Int, section_index: Int, into: Frames) -> Result[Frames, failure.LinkError] {
  let unit = resolution.objects[object_index]
  let found = records(unit, unit.sections[section_index])?
  let table = unit.relocations[section_index]
  let count = object.relocation_count(table)
  let offsets = table.offsets
  let symbols = table.symbols
  let symbol_table = unit.symbols
  var first_offset: List[Int] = [-1 for _ in found.starts]
  for index in range(count) {
    let offset = offsets[index]
    let record = record_at(found, offset)
    if record >= 0 and !found.cie[record] and (first_offset[record] < 0 or offset < first_offset[record]) { first_offset[record] = offset }
  }
  var roots = into.roots
  var later = into.later
  var root_names = into.root_names
  var later_names = into.later_names
  let symbols_total = object.symbol_count(symbol_table)
  for index in range(count) {
    let offset = offsets[index]
    let symbol_index = symbols[index]
    let record = record_at(found, offset)
    let target = section_of(resolution, object_index, symbol_index)
    var name = ""
    if symbol_index >= unit.first_global and symbol_index < symbols_total {
      let key = symnames.symbol_key_at(symbol_table, symbol_index)
      if key not in resolution.sites { name = key }
    }
    if record < 0 or found.cie[record] {
      if target != null { roots += [target] }
      if name != "" { root_names += [name] }
    } else if offset != first_offset[record] {
      # The function is the FDE's first relocation. Without one, the record keeps nothing alive.
      var owner: Ref? = null
      var seen_function = false
      for at in range(count) {
        if !seen_function and offsets[at] == first_offset[record] {
          owner = section_of(resolution, object_index, symbols[at])
          seen_function = true
        }
      }
      if owner == null {
        if target != null { roots += [target] }
        if name != "" { root_names += [name] }
      } else {
        let slot = f"{owner.object} {owner.section}"
        if target != null { later[slot] = (later.get(slot) ?? []) + [target] }
        if name != "" { later_names[slot] = (later_names.get(slot) ?? []) + [name] }
      }
    }
  }
  Ok(Frames(roots: roots, later: later, root_names: root_names, later_names: later_names))
}

## Marks every section reachable from the roots and discards the rest. The roots are the entry symbol, `-u`,
## `--require-defined`, `--undefined-glob` and `--init`/`--fini` symbols, sections that are retained or run by the
## runtime, and the CIEs of `.eh_frame`. A `.eh_frame` FDE keeps what it refers to besides its function alive only while
## the function is. A reference to `__start_NAME` or `__stop_NAME` that nothing defines keeps every loaded section of that
## name alive. Undefined symbols are not reported here.
export pure collect(resolution: plan.Resolution, wanted: request.Request, exported: Map[Bool]? = null) -> Result[Collected, failure.LinkError] {
  let objects = resolution.objects
  let compiled_globs = unresolved.globs(wanted.undefined_globs)?
  var live: List[List[Bool]] = []
  var named: Map[List[Ref]] = {}
  var queue: List[Ref] = []
  for object_index, unit in objects {
    var flags: List[Bool] = []
    for section_index, section in unit.sections {
      let loaded = is_loaded(section)
      flags += [!loaded]
      if loaded {
        let identifier = boundaries.is_identifier(section.name)
        if identifier {
          let patchable = patchable_owner(unit, section_index)
          if patchable == null {
            named[section.name] = (named.get(section.name) ?? []) + [Ref(object: object_index, section: section_index)]
          }
        }
      }
    }
    live += [flags]
  }
  var frames = Frames(roots: [], later: {}, root_names: [], later_names: {})
  var roots: List[Ref] = []
  for object_index, unit in objects {
    for section_index, section in unit.sections {
      let loaded = is_loaded(section)
      if !loaded { continue }
      if section.name == EH_FRAME {
        live[object_index][section_index] = true
        frames = frames_of(resolution, object_index, section_index, frames)?
      } else {
        let root = is_root(section)
        if root {
          roots += [Ref(object: object_index, section: section_index)]
        }
      }
    }
  }
  var marked: Map[Bool] = {}
  var symbol_roots = wanted.undefined
  symbol_roots += wanted.require_defined
  symbol_roots += [wanted.entry, wanted.init ?? "_init", wanted.fini ?? "_fini"]
  for name in symbol_roots {
    let key = symnames.key(name)
    marked[key] = true
    if let Ok(site) = resolution.sites.get(key) {
      let target = section_of(resolution, site.object, site.symbol)
      if target != null { roots += [target] }
    }
  }
  if !compiled_globs.is_empty() {
    for {key: name, value: site} in resolution.sites {
      if !unresolved.matches(compiled_globs, name) { continue }
      let target = section_of(resolution, site.object, site.symbol)
      if target != null { roots += [target] }
    }
  }
  if let table = exported {
    for {key: name, value: on} in table {
      if !on { continue }
      if let Ok(site) = resolution.sites.get(name) {
        let target = section_of(resolution, site.object, site.symbol)
        if target != null { roots += [target] }
      }
    }
  } else if wanted.output_kind is request.Shared or wanted.export_dynamic or wanted.gc_keep_exported {
    for object_index, unit in objects {
      let table = unit.symbols
      for index in range(unit.first_global, object.symbol_count(table)) {
        let tag = object.symbol_place_tag(table, index)
        if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON or tag == object.PLACE_ABSOLUTE { continue }
        let okay = bindable(table, index)
        if !okay { continue }
        let target = section_of(resolution, object_index, index)
        if target != null { roots += [target] }
      }
    }
  }
  if wanted.gc_keep_exported and exported != null {
    for object_index, unit in objects {
      let table = unit.symbols
      for index in range(unit.first_global, object.symbol_count(table)) {
        let tag = object.symbol_place_tag(table, index)
        if tag == object.PLACE_UNDEFINED or tag == object.PLACE_COMMON or tag == object.PLACE_ABSOLUTE { continue }
        let okay = bindable(table, index)
        if !okay { continue }
        let target = section_of(resolution, object_index, index)
        if target != null { roots += [target] }
      }
    }
  }
  for name in frames.root_names { marked[name] = true }
  roots += frames.roots
  for target in roots {
    if !live[target.object][target.section] {
      live[target.object][target.section] = true
      queue += [target]
    }
  }

  var head = 0
  while head < queue.len() {
    let item = queue[head]
    head += 1
    let slot = f"{item.object} {item.section}"
    var reached: List[Ref] = frames.later.get(slot) ?? []
    for name in frames.later_names.get(slot) ?? [] { marked[name] = true }
    let unit = objects[item.object]
    let table = unit.relocations[item.section]
    let entry_symbols = table.symbols
    let symbol_table = unit.symbols
    let symbol_count = object.symbol_count(symbol_table)
    for index in range(object.relocation_count(table)) {
      let symbol_index = entry_symbols[index]
      let target = section_of(resolution, item.object, symbol_index)
      if target != null { reached += [target] }
      if symbol_index >= unit.first_global and symbol_index < symbol_count {
        let key = symnames.symbol_key_at(symbol_table, symbol_index)
        if key not in resolution.sites { marked[key] = true }
      }
      reached += bounded(resolution, named, item.object, symbol_index)
    }
    for target in reached {
      if !live[target.object][target.section] {
        live[target.object][target.section] = true
        queue += [target]
      }
    }
  }

  var removed: List[Str] = []
  var kept: List[object.Object] = []
  let empty = object.empty_relocations()
  for object_index, unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    for section_index, section in unit.sections {
      if live[object_index][section_index] { continue }
      if let owner = patchable_owner(unit, section_index) {
        if live[object_index][owner] { continue }
      }
      removed += [f"{paths.label(unit.name)}:({section.name})"]
      sections[section_index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
      relocations[section_index] = empty
    }
    kept += [{...unit, sections: sections, relocations: relocations}]
  }
  Ok(Collected(objects: kept, removed: removed, marked: marked))
}
