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

## The objects with their unreachable sections discarded, and one `FILE:(SECTION)` line for each of them in input order.
export type Collected = {objects: List[object.Object], removed: List[Str]}

# One section of one object.
type Ref = {object: Int, section: Int}

# What `.eh_frame` contributes. Each CIE's relocation targets are roots. The targets of an FDE's relocations after the
# first (the function's) stay alive with the function's section, which `later` is keyed by as "OBJECT SECTION".
type Frames = {roots: List[Ref], later: Map[List[Ref]]}

const EH_FRAME = ".eh_frame"
const KEPT_PREFIXES = [".ctors", ".dtors", ".init", ".fini"]
const START = "__start_"
const STOP = "__stop_"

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
  var owner = object_index
  var symbol = unit.symbols[index]
  if index >= unit.first_global {
    if let Ok(site) = resolution.sites.get(symbol.name) {
      owner = site.object
      symbol = resolution.objects[site.object].symbols[site.symbol]
    }
  }
  match symbol.place {
    object.InSection(section) => Ref(object: owner, section: section)
    object.InObject(other, section) => if other < resolution.objects.len() { Ref(object: other, section: section) } else { null }
    else => null
  }
}

# The sections named by __start_NAME or __stop_NAME that nothing defines.
pure bounded(resolution: plan.Resolution, named: Map[List[Ref]], object_index: Int, index: Int) -> List[Ref] {
  let unit = resolution.objects[object_index]
  let name = unit.symbols[index].name
  if index < unit.first_global or name in resolution.sites { return [] }
  for prefix in [START, STOP] {
    if name.starts_with(prefix) { return named.get(name.byte_slice(prefix.byte_len())) ?? [] }
  }
  []
}

# Where each record of an .eh_frame section starts, and whether it is a CIE.
type Records = {starts: List[Int], cie: List[Bool], end: Int}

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
  let entries = unit.relocations[section_index]
  var first_offset: List[Int] = [-1 for _ in found.starts]
  for entry in entries {
    let record = record_at(found, entry.offset)
    if record >= 0 and !found.cie[record] and (first_offset[record] < 0 or entry.offset < first_offset[record]) { first_offset[record] = entry.offset }
  }
  var roots = into.roots
  var later = into.later
  for entry in entries {
    let record = record_at(found, entry.offset)
    let target = section_of(resolution, object_index, entry.symbol)
    if target == null { continue }
    if record < 0 or found.cie[record] {
      roots += [target]
    } else if entry.offset != first_offset[record] {
      # The function is the FDE's first relocation. Without one, the record keeps nothing alive.
      let function = entries |> where .offset == first_offset[record]
      let owner = section_of(resolution, object_index, function[0].symbol)
      if owner == null { roots += [target] } else { later[f"{owner.object} {owner.section}"] = (later.get(f"{owner.object} {owner.section}") ?? []) + [target] }
    }
  }
  Ok(Frames(roots: roots, later: later))
}

## Marks every section reachable from the roots and discards the rest. The roots are the entry symbol, `-u`,
## `--require-defined`, `--undefined-glob` and `--init`/`--fini` symbols, sections that are retained or run by the
## runtime, and the CIEs of `.eh_frame`. A `.eh_frame` FDE keeps what it refers to besides its function alive only while
## the function is. A reference to `__start_NAME` or `__stop_NAME` that nothing defines keeps every loaded section of that
## name alive. Undefined symbols are not reported here.
export pure collect(resolution: plan.Resolution, wanted: request.Request) -> Result[Collected, failure.LinkError] {
  let objects = resolution.objects
  let compiled_globs = unresolved.globs(wanted.undefined_globs)?
  var live: List[List[Bool]] = []
  var named: Map[List[Ref]] = {}
  var queue: List[Ref] = []
  for object_index, unit in objects {
    var flags: List[Bool] = []
    for section_index, section in unit.sections {
      flags += [!is_loaded(section)]
      if is_loaded(section) and boundaries.is_identifier(section.name) {
        named[section.name] = (named.get(section.name) ?? []) + [Ref(object: object_index, section: section_index)]
      }
    }
    live += [flags]
  }
  var frames = Frames(roots: [], later: {})
  var roots: List[Ref] = []
  for object_index, unit in objects {
    for section_index, section in unit.sections {
      if !is_loaded(section) { continue }
      if section.name == EH_FRAME {
        live[object_index][section_index] = true
        frames = frames_of(resolution, object_index, section_index, frames)?
      } else if is_root(section) {
        roots += [Ref(object: object_index, section: section_index)]
      }
    }
  }
  var symbol_roots = wanted.undefined
  symbol_roots += wanted.require_defined
  symbol_roots += [wanted.entry, wanted.init ?? "_init", wanted.fini ?? "_fini"]
  for name in symbol_roots {
    if let Ok(site) = resolution.sites.get(name) {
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
    var reached: List[Ref] = frames.later.get(f"{item.object} {item.section}") ?? []
    for entry in objects[item.object].relocations[item.section] {
      let target = section_of(resolution, item.object, entry.symbol)
      if target != null { reached += [target] }
      reached += bounded(resolution, named, item.object, entry.symbol)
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
  for object_index, unit in objects {
    var sections = unit.sections
    var relocations = unit.relocations
    for section_index, section in unit.sections {
      if live[object_index][section_index] { continue }
      removed += [f"{paths.label(unit.name)}:({section.name})"]
      sections[section_index] = {...section, kind: abi.SHT_NULL, size: 0, data: b""}
      relocations[section_index] = []
    }
    kept += [{...unit, sections: sections, relocations: relocations}]
  }
  Ok(Collected(objects: kept, removed: removed))
}
