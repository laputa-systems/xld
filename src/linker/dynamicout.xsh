##! The tables of a dynamic output: the interpreter, dynamic symbols and strings, hash tables, the procedure linkage
##! table and its words, the dynamic relocations and the dynamic section. Layout follows the donor's chunks (MIT, mold).

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.dynamic.hash as hashes
use src.dynamic.plt as pltcode
use src.dynamic.versions as vtable
use src.elf.shared as elfshared
use src.emit.pack
use src.emit.strtab
use src.io.inputs as inputs
use src.linker.dynamic as dynsec
use src.linker.got
use src.linker.versioning
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.pie as relocpie

const STV_INTERNAL = 1
const STV_HIDDEN = 2
const STV_PROTECTED = 3
const STT_FUNC = 2
const STT_GNU_IFUNC = 10
const SHT_HASH = 5
const SHT_DYNSYM = 11
const SHT_GNU_HASH = 1879047926
const SHT_GNU_VERDEF = 1879048189
const SHT_GNU_VERNEED = 1879048190
const SHT_GNU_VERSYM = 1879048191
const SYMBOL_SIZE = 24
const RELA_SIZE = 24
const WORD_SIZE = 8
const PLT_HEADER_SIZE = 24
const SHF_ALLOC = 2
const SHF_WRITE = 1
const SHF_EXECINSTR = 4
const HIGH32 = 4294967296
const R_X86_64_GLOB_DAT = 6
const R_AARCH64_GLOB_DAT = 1025
const AMD64_PCREL = [2, 13, 15, 24, 25]
const ARM64_PCREL = [275, 276]

## The global names a reference may leave undefined: every public definition of a shared library, and for a shared
## output every undefined name its objects mention, which the loader resolves.
export pure external_names(objects: List[object.Object], libraries: List[inputs.DynamicInput], kind: request.OutputKind) -> Map[Bool] {
  var names: Map[Bool] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined { continue }
      if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      if symbol.bind != abi.STB_GLOBAL and symbol.bind != abi.STB_WEAK { continue }
      if !symbol.hidden { names[symbol.name] = true }
      if symbol.version != "" { names[f"{symbol.name}@{symbol.version}"] = true }
    }
  }
  if kind == request.Shared {
    for unit in objects {
      for index in range(unit.first_global, unit.symbols.len()) {
        let symbol = unit.symbols[index]
        if symbol.place is object.Undefined { names[symbol.name] = true }
      }
    }
  }
  names
}

pure is_function(symbol: object.Symbol) -> Bool {
  symbol.kind == STT_FUNC or symbol.kind == STT_GNU_IFUNC
}

pure bindable(symbol: object.Symbol) -> Bool {
  let globally_visible = symbol.visibility == 0 or symbol.visibility == STV_PROTECTED
  (symbol.bind == abi.STB_GLOBAL or symbol.bind == abi.STB_WEAK) and globally_visible
}

pure protected_by_bsymbolic(symbol: object.Symbol, wanted: request.Request) -> Bool {
  match wanted.bsymbolic {
    request.BindNone => false
    request.BindAll => true
    request.BindFunctions => is_function(symbol)
    request.BindNonWeak => symbol.bind != abi.STB_WEAK
    request.BindNonWeakFunctions => symbol.bind != abi.STB_WEAK and is_function(symbol)
  }
}

pure preemptible(symbol: object.Symbol, wanted: request.Request, applied: versioning.Applied?, name: Str) -> Bool {
  if !bindable(symbol) { return false }
  if let settings = applied {
    if let Ok(exported) = settings.exported.get(name) {
      if !exported { return false }
      if protected_by_bsymbolic(symbol, wanted) and !(settings.listed.get(name) ?? false) { return false }
      return true
    }
  }
  !protected_by_bsymbolic(symbol, wanted)
}

type Export = {name: Str, symbol: object.Symbol, binding: vtable.Binding? = null, raw: Str? = null}

pure exports_of(objects: List[object.Object], sites: Map[plan.Site], wanted: request.Request, applied: versioning.Applied?, kind: request.OutputKind) -> List[Export] {
  var result: List[Export] = []
  for object_index, unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if !bindable(symbol) { continue }
      if symbol.place is object.Undefined or symbol.place is object.Common or symbol.place is object.Absolute { continue }
      if let Ok(site) = sites.get(symbol.name) {
        if site.object != object_index or site.symbol != index { continue }
        var take = kind == request.Shared
        if let settings = applied { take = settings.exported.get(symbol.name) ?? false }
        if take { result += [Export(name: symbol.name, symbol: symbol)] }
      }
    }
  }
  result
}

pure call_through_plt(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => amd64.call_through_plt(kind)
    request.Arm64 => arm64.call_through_plt(kind)
  }
}

pure field_width(machine: request.Machine, kind: Int) -> Int? {
  match machine {
    request.Amd64 => amd64.width(kind)
    request.Arm64 => arm64.width(kind)
  }
}

pure plt_names(objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], import_set: Map[Bool], machine: request.Machine, libraries: List[inputs.DynamicInput]) -> List[Str] {
  var seen: Map[Bool] = {}
  var names: List[Str] = []
  for unit in objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(SHF_ALLOC) == 0 { continue }
      for entry in unit.relocations[section_index] {
        if !call_through_plt(machine, entry.kind) { continue }
        if entry.symbol < unit.first_global { continue }
        let raw = unit.symbols[entry.symbol].name
        if raw in sites or raw in extra { continue }
        if !(raw in import_set) { continue }
        let name = canonical_name(raw, libraries)
        if name not in seen {
          seen[name] = true
          names += [name]
        }
      }
    }
  }
  names
}

# One dynamic relocation whose target has no name: a module identifier or a thread-local descriptor.
type FixedSpec = {place_owner: Int, place_section: Int, place_offset: Int, kind: Int, addend: Int, target: object.Symbol? = null}

# One relocatable place whose contents become the load address plus a linked address.
type RelativeSpec = {place_owner: Int, place_section: Int, place_offset: Int, target: object.Symbol, addend: Int}

# One dynamic relocation that names a dynamic symbol.
type NamedSpec = {place_owner: Int, place_section: Int, place_offset: Int, kind: Int, name: Str, addend: Int}

pure local_target(symbol: object.Symbol) -> object.Symbol? {
  match symbol.place {
    object.Absolute => null
    object.Undefined => null
    object.Common => null
    else => object.Symbol(name: "", value: symbol.value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: symbol.place)
  }
}

pure input_local_target(unit_index: Int, symbol: object.Symbol) -> object.Symbol? {
  match symbol.place {
    object.InSection(section) => object.Symbol(name: "", value: symbol.value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(unit_index, section))
    object.InObject(_, _) => object.Symbol(name: "", value: symbol.value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: symbol.place)
    else => null
  }
}

pure global_reference(name: Str) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)
}

pure pcrel_reference(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind in AMD64_PCREL
    request.Arm64 => kind in ARM64_PCREL
  }
}

pure function_kind(kind: Int) -> Bool {
  kind == STT_FUNC or kind == STT_GNU_IFUNC
}

pure version_base(name: Str) -> Str {
  for index in range(name.byte_len()) {
    if (name.byte_at(index) ?? 0) == 64 { return name.byte_slice(0, index) }
  }
  name
}

pure version_suffix(name: Str) -> Str? {
  for index in range(name.byte_len()) {
    if (name.byte_at(index) ?? 0) != 64 { continue }
    var start = index + 1
    if start < name.byte_len() and (name.byte_at(start) ?? 0) == 64 { start += 1 }
    if start >= name.byte_len() { return null }
    return name.byte_slice(start)
  }
  null
}

pure library_binding(input: inputs.DynamicInput, symbol: elfshared.Symbol) -> vtable.Binding {
  if symbol.version != "" and symbol.version_index > 1 {
    vtable.Needed(input.library.soname ?? input.path, symbol.version, symbol.version_index)
  } else {
    vtable.Plain
  }
}

type LibrarySymbol = {input: inputs.DynamicInput, symbol: elfshared.Symbol}

type CopyAlloc = {name: Str, offset: Int}

type ImportPlan = {
  symbols: List[object.Symbol],
  exports: List[Export],
  promoted: Map[Bool],
  canonical: List[Str],
  copies: List[CopyAlloc],
  size: Int,
  align: Int,
  aliases: List[Str],
  alias_of: Map[Str],
}

pure library_symbol(name: Str, libraries: List[inputs.DynamicInput]) -> LibrarySymbol? {
  let base = version_base(name)
  let suffix = version_suffix(name)
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined or symbol.name != base { continue }
      if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      if symbol.bind != abi.STB_GLOBAL and symbol.bind != abi.STB_WEAK { continue }
      if suffix != null {
        if symbol.version != (suffix ?? "") { continue }
      } else if symbol.hidden {
        continue
      }
      return LibrarySymbol(input: input, symbol: symbol)
    }
  }
  null
}

pure target_key(symbol: elfshared.Symbol) -> Str {
  if symbol.version != "" { f"{symbol.name}@{symbol.version}" } else { symbol.name }
}

pure canonical_name(name: Str, libraries: List[inputs.DynamicInput]) -> Str {
  if let found = library_symbol(name, libraries) { return target_key(found.symbol) }
  name
}

pure import_raw(name: Str, libraries: List[inputs.DynamicInput]) -> Str {
  if version_suffix(name) != null { return version_base(name) }
  if let found = library_symbol(name, libraries) { return found.symbol.name }
  name
}

pure alias_cluster(input: inputs.DynamicInput, target: elfshared.Symbol) -> List[elfshared.Symbol] {
  var found: List[elfshared.Symbol] = []
  for symbol in input.library.symbols {
    if symbol.undefined or symbol.hidden { continue }
    if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
    if symbol.bind != abi.STB_GLOBAL and symbol.bind != abi.STB_WEAK { continue }
    if symbol.value != target.value or symbol.kind != target.kind { continue }
    found += [symbol]
  }
  found
}

pure plan_imports(objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], import_set: Map[Bool], libraries: List[inputs.DynamicInput], machine: request.Machine, wanted: request.Request) -> Result[ImportPlan, failure.LinkError] {
  let empty = ImportPlan(symbols: [], exports: [], promoted: {}, canonical: [], copies: [], size: 0, align: 1, aliases: [], alias_of: {})
  if wanted.output_kind != request.Exec { return Ok(empty) }
  var aliases: List[Str] = []
  var alias_of: Map[Str] = {}
  var seen_alias: Map[Bool] = {}
  for unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if !(symbol.place is object.Undefined) { continue }
      let name = symbol.name
      if name in sites or name in extra or name not in import_set or name in seen_alias { continue }
      seen_alias[name] = true
      if let found = library_symbol(name, libraries) {
        let key = target_key(found.symbol)
        if key != name {
          aliases += [name]
          alias_of[name] = key
        }
      }
    }
  }
  var symbols: List[object.Symbol] = []
  var exports: List[Export] = []
  var promoted: Map[Bool] = {}
  var canonical: List[Str] = []
  var copies: List[CopyAlloc] = []
  var handled: Map[Bool] = {}
  var size = 0
  var widest = 1
  let absolute = relocpie.absolute_64(machine)
  for unit in objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      if section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
      let read_only = section.flags.word_and(SHF_WRITE) == 0
      for entry in unit.relocations[section_index] {
        if entry.symbol < unit.first_global or entry.symbol >= unit.symbols.len() { continue }
        let target = unit.symbols[entry.symbol]
        let name = target.name
        if name in sites or name in extra or name not in import_set or name in handled { continue }
        if !(target.place is object.Undefined) { continue }
        if !(got.reference(machine, entry.kind) is relocation.Address) { continue }
        let triggered = pcrel_reference(machine, entry.kind) or relocpie.narrow_absolute(machine, entry.kind) != null or (entry.kind == absolute and read_only)
        if !triggered { continue }
        guard let found = library_symbol(name, libraries) else { continue }
        let input = found.input
        let source = found.symbol
        let key = target_key(source)
        if key in handled { continue }
        handled[key] = true
        handled[name] = true
        var names_for_key: List[Str] = [key]
        for alias in aliases {
          if (alias_of.get(alias) ?? "") != key { continue }
          names_for_key += [alias]
        }
        if function_kind(source.kind) {
          for item in names_for_key {
            handled[item] = true
            promoted[item] = true
          }
          canonical += [key]
          let export_symbol = object.Symbol(name: key, value: 0, size: 0, bind: source.bind, kind: source.kind, visibility: 0, place: object.Undefined)
          exports += [Export(name: key, symbol: export_symbol, binding: library_binding(input, source), raw: source.name)]
        } else {
          if source.visibility == STV_PROTECTED {
            return Err(failure.LinkError.Usage(message: f"{input.path}: cannot create a copy relocation for protected symbol '{source.name}'; recompile with -fPIC"))
          }
          if !wanted.z_copyreloc {
            return Err(failure.LinkError.Usage(message: f"-z nocopyreloc: {input.path}: cannot create a copy relocation for symbol '{source.name}'; recompile with -fPIC"))
          }
          let alignment = if source.align > 0 { source.align } else { 1 }
          let offset = (size + alignment - 1) / alignment * alignment
          size = offset + source.size
          if alignment > widest { widest = alignment }
          copies += [CopyAlloc(name: key, offset: offset)]
          for item in names_for_key {
            handled[item] = true
            promoted[item] = true
            symbols += [object.Symbol(name: item, value: offset, size: source.size, bind: source.bind, kind: source.kind, visibility: 0, place: object.InSection(0))]
          }
          exports += [Export(name: key, symbol: object.Symbol(name: key, value: 0, size: source.size, bind: source.bind, kind: source.kind, visibility: 0, place: object.Undefined), binding: library_binding(input, source), raw: source.name)]
          for alias in alias_cluster(input, source) {
            if alias.name == source.name or alias.name in handled or alias.name in sites { continue }
            let alias_key = target_key(alias)
            if alias_key in handled { continue }
            handled[alias.name] = true
            handled[alias_key] = true
            promoted[alias.name] = true
            promoted[alias_key] = true
            symbols += [object.Symbol(name: alias.name, value: offset, size: alias.size, bind: alias.bind, kind: alias.kind, visibility: 0, place: object.InSection(0))]
            exports += [Export(name: alias.name, symbol: object.Symbol(name: alias.name, value: 0, size: alias.size, bind: alias.bind, kind: alias.kind, visibility: 0, place: object.Undefined), binding: library_binding(input, alias), raw: alias.name)]
          }
        }
      }
    }
  }
  Ok(ImportPlan(symbols: symbols, exports: exports, promoted: promoted, canonical: canonical, copies: copies, size: size, align: widest, aliases: aliases, alias_of: alias_of))
}

enum TargetDecision { Relative, Named, Absent }

pure decide(name: Str, kind: request.OutputKind, sites: Map[plan.Site], objects: List[object.Object], import_set: Map[Bool], wanted: request.Request, applied: versioning.Applied?, extra: Map[object.Symbol]) -> TargetDecision {
  if let Ok(site) = sites.get(name) {
    let symbol = objects[site.object].symbols[site.symbol]
    if kind == request.Shared and preemptible(symbol, wanted, applied, name) { return Named }
    return Relative
  }
  if let Ok(symbol) = extra.get(name) {
    if kind == request.Shared and preemptible(symbol, wanted, applied, name) { return Named }
    if symbol.place is object.Absolute or symbol.place is object.Undefined { return Absent }
    return Relative
  }
  if name in import_set { return Named }
  Absent
}

pure got_section(base: object.Object) -> Int {
  for index, section in base.sections {
    if section.name == ".got" and section.kind == abi.SHT_PROGBITS { return index }
  }
  -1
}

pure sonames(libraries: List[inputs.DynamicInput]) -> List[Str] {
  var seen: Map[Bool] = {}
  var names: List[Str] = []
  for input in libraries {
    let name = input.library.soname ?? input.path
    if name not in seen {
      seen[name] = true
      names += [name]
    }
  }
  names
}

type ImportInfo = {bind: Int, kind: Int, visibility: Int, binding: vtable.Binding}

pure import_info(name: Str, libraries: List[inputs.DynamicInput], objects: List[object.Object]) -> ImportInfo {
  if let found = library_symbol(name, libraries) {
    let symbol = found.symbol
    return ImportInfo(bind: symbol.bind, kind: symbol.kind, visibility: 0, binding: library_binding(found.input, symbol))
  }
  for unit in objects {
    for index in range(unit.first_global, unit.symbols.len()) {
      let symbol = unit.symbols[index]
      if symbol.name == name and symbol.place is object.Undefined {
        return ImportInfo(bind: symbol.bind, kind: symbol.kind, visibility: symbol.visibility, binding: vtable.Undef)
      }
    }
  }
  ImportInfo(bind: abi.STB_GLOBAL, kind: 0, visibility: 0, binding: vtable.Undef)
}

type DynEntry = {name: Str, raw: Str, info: Int, other: Int, size: Int, defined: Bool}

# Builds the dynamic tables and their section parts: .hash, .gnu.hash, .dynsym, .dynstr, .gnu.version,
# .gnu.version_d and .gnu.version_r.
type Tables = {
  parts: List[linker.Part],
  dynindex: Map[Int],
  dynstr: strtab.Table,
  names: List[Str],
  versym: Bool,
  verneed_count: Int,
  verdef_count: Int,
}

pure build_tables(objects: List[object.Object], machine: request.Machine, wanted: request.Request, libraries: List[inputs.DynamicInput], sites: Map[plan.Site], import_names: List[Str], exports: List[Export], strings_tail: List[Str], applied: versioning.Applied?) -> Result[Tables, failure.LinkError] {
  let export_names = [entry.raw ?? entry.name for entry in exports]
  let order = hashes.gnu_order(export_names)
  var exports_ordered: List[Export] = []
  for index in order { exports_ordered += [exports[index]] }
  var entries: List[DynEntry] = []
  var bindings: List[vtable.Binding] = []
  for name in import_names {
    let info = import_info(name, libraries, objects)
    entries += [DynEntry(name: name, raw: import_raw(name, libraries), info: info.bind * 16 + info.kind, other: info.visibility, size: 0, defined: false)]
    bindings += [info.binding]
  }
  for entry in exports_ordered {
    let raw = entry.raw ?? entry.name
    entries += [DynEntry(name: entry.name, raw: raw, info: entry.symbol.bind * 16 + entry.symbol.kind, other: entry.symbol.visibility, size: entry.symbol.size, defined: true)]
    var binding = vtable.Plain
    if let settings = applied {
      match settings.version.get(entry.name) {
        Ok(version) => { binding = vtable.Defined(version, settings.hidden.get(entry.name) ?? false) }
        Err(_) => ()
      }
    }
    if entry.binding != null { binding = entry.binding ?? vtable.Plain }
    bindings += [binding]
  }
  var definitions: List[Str] = []
  if let settings = applied { definitions = settings.definitions }
  let version_plan = vtable.plan(vtable.Request(soname: versioning.verdef_base(wanted), definitions: definitions, guarded: [], symbols: bindings))?
  var strings: List[Str] = []
  for entry in entries { strings += [entry.raw] }
  strings += strings_tail
  strings += version_plan.strings
  let table = strtab.build(strings)
  var offsets: Map[Int] = {}
  for name in version_plan.strings { offsets[name] = strtab.offset(table, name) }
  let encoded = vtable.encode(version_plan, offsets)?
  var dynindex: Map[Int] = {}
  for index, entry in entries { dynindex[entry.name] = index + 1 }
  var dynsym_data_parts: List[Bytes] = [pack.padding(SYMBOL_SIZE)?]
  var dynsym_symbols: List[object.Symbol] = []
  var refs: Map[Int] = {}
  var fills: List[object.Relocation] = []
  for index, entry in entries {
    let name_offset = strtab.offset(table, entry.raw)
    dynsym_data_parts += [
      pack.field(name_offset, 4)?, pack.field(entry.info, 1)?, pack.field(entry.other, 1)?, pack.field(0, 2)?,
      pack.word(0), pack.field(entry.size, 8)?,
    ]
    if entry.defined {
      if entry.name not in refs {
        refs[entry.name] = dynsym_symbols.len()
        dynsym_symbols += [global_reference(entry.name)]
      }
      fills += [object.Relocation(offset: (index + 1) * SYMBOL_SIZE + 8, kind: relocpie.absolute_64(machine), symbol: refs[entry.name] ?? 0, addend: 0)]
    }
  }
  let dynsym_data = bytes.concat(dynsym_data_parts)
  let dynsym = linker.Part(
    sections: [object.Section(name: ".dynsym", kind: SHT_DYNSYM, flags: SHF_ALLOC, align: 8, entry_size: SYMBOL_SIZE, size: dynsym_data.len(), link: 0, info: 0, data: dynsym_data)],
    symbols: dynsym_symbols,
    relocations: [fills],
  )
  var parts: List[linker.Part] = []
  var sysv_names = [""]
  for entry in entries { sysv_names += [entry.raw] }
  let style = wanted.hash_style ?? request.HashBoth
  if style == request.HashSysv or style == request.HashBoth {
    let sysv_data = hashes.sysv(sysv_names)?
    parts += [linker.Part(
      sections: [object.Section(name: ".hash", kind: SHT_HASH, flags: SHF_ALLOC, align: 4, entry_size: 4, size: sysv_data.len(), link: 0, info: 0, data: sysv_data)],
      symbols: [], relocations: [[]],
    )]
  }
  if style == request.HashGnu or style == request.HashBoth {
    var gnu_names: List[Str] = []
    for entry in exports_ordered { gnu_names += [entry.raw ?? entry.name] }
    let gnu_data = hashes.gnu(gnu_names, 1 + import_names.len())?
    parts += [linker.Part(
      sections: [object.Section(name: ".gnu.hash", kind: SHT_GNU_HASH, flags: SHF_ALLOC, align: 8, entry_size: 0, size: gnu_data.len(), link: 0, info: 0, data: gnu_data)],
      symbols: [], relocations: [[]],
    )]
  }
  parts += [dynsym, linker.Part(
    sections: [object.Section(name: ".dynstr", kind: abi.SHT_STRTAB, flags: SHF_ALLOC, align: 1, entry_size: 0, size: table.data.len(), link: 0, info: 0, data: table.data)],
    symbols: [], relocations: [[]],
  )]
  if encoded.versym.len() > 0 {
    parts += [linker.Part(
      sections: [object.Section(name: ".gnu.version", kind: SHT_GNU_VERSYM, flags: SHF_ALLOC, align: 2, entry_size: 2, size: encoded.versym.len(), link: 0, info: 0, data: encoded.versym)],
      symbols: [], relocations: [[]],
    )]
  }
  if encoded.verdef_count > 0 {
    parts += [linker.Part(
      sections: [object.Section(name: ".gnu.version_d", kind: SHT_GNU_VERDEF, flags: SHF_ALLOC, align: 4, entry_size: 0, size: encoded.verdef.len(), link: 0, info: encoded.verdef_count, data: encoded.verdef)],
      symbols: [], relocations: [[]],
    )]
  }
  if encoded.verneed_count > 0 {
    parts += [linker.Part(
      sections: [object.Section(name: ".gnu.version_r", kind: SHT_GNU_VERNEED, flags: SHF_ALLOC, align: 4, entry_size: 0, size: encoded.verneed.len(), link: 0, info: encoded.verneed_count, data: encoded.verneed)],
      symbols: [], relocations: [[]],
    )]
  }
  Ok(Tables(parts: parts, dynindex: dynindex, dynstr: table, names: sysv_names, versym: encoded.versym.len() > 0, verneed_count: encoded.verneed_count, verdef_count: encoded.verdef_count))
}

pure add_unique(list: List[Str], name: Str) -> List[Str] {
  if name in list { return list }
  list + [name]
}

pure place_symbol(owner: Int, section: Int) -> object.Symbol {
  object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(owner, section))
}

# Finds the dynamic relocations from the input objects and the base linker object, and the names they need.
type Scan = {
  relative: List[RelativeSpec],
  named: List[NamedSpec],
  fixed: List[FixedSpec],
  imports: List[Str],
}

pure scan_got(scan: Scan, base: object.Object, got_index: Int, machine: request.Machine, kind: request.OutputKind, sites: Map[plan.Site], objects: List[object.Object], import_set: Map[Bool], promoted: Map[Bool], extra: Map[object.Symbol], objects_len: Int, wanted: request.Request, applied: versioning.Applied?, libraries: List[inputs.DynamicInput]) -> Scan {
  if got_index < 0 { return scan }
  var result = scan
  let absolute = relocpie.absolute_64(machine)
  for entry in base.relocations[got_index] {
    if entry.kind != absolute { continue }
    let target = base.symbols[entry.symbol]
    if entry.symbol < base.first_global {
      let local = local_target(target)
      if local != null and kind != request.Exec {
        result.relative += [RelativeSpec(place_owner: objects_len, place_section: got_index, place_offset: entry.offset, target: local ?? target, addend: entry.addend)]
      }
      continue
    }
    let name = target.name
    if kind == request.Exec and name in promoted { continue }
    match decide(name, kind, sites, objects, import_set, wanted, applied, extra) {
      Relative => {
        if kind != request.Exec {
          result.relative += [RelativeSpec(place_owner: objects_len, place_section: got_index, place_offset: entry.offset, target: global_reference(name), addend: entry.addend)]
        }
      }
      Named => {
        let key = canonical_name(name, libraries)
        result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: entry.offset, kind: relocpie.glob_dat(machine), name: key, addend: 0)]
        result.imports = add_unique(result.imports, key)
      }
      Absent => ()
    }
  }
  result
}

pure scan_objects(scan: Scan, objects: List[object.Object], object_index: Int, machine: request.Machine, kind: request.OutputKind, sites: Map[plan.Site], import_set: Map[Bool], promoted: Map[Bool], extra: Map[object.Symbol], slots: Map[Int], got_index: Int, objects_len: Int, wanted: request.Request, applied: versioning.Applied?, libraries: List[inputs.DynamicInput]) -> Result[Scan, failure.LinkError] {
  let unit = objects[object_index]
  let absolute = relocpie.absolute_64(machine)
  var result = scan
  var seen_fixed: Map[Bool] = {}
  for section_index, section in unit.sections {
    if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(SHF_ALLOC) == 0 { continue }
    if section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
    for entry in unit.relocations[section_index] {
      let meaning = got.reference(machine, entry.kind)
      let narrow = relocpie.narrow_absolute(machine, entry.kind)
      if narrow != null and kind != request.Exec {
        let target = unit.symbols[entry.symbol]
        if !(target.place is object.Absolute) {
          let label = if target.name == "" { "a local symbol" } else { target.name }
          return Err(failure.unsupported(f"{unit.name}:({section.name}): {narrow} relocation against {label} needs a copy relocation or -fPIC"))
        }
      }
      if entry.kind == absolute {
        let writable = section.flags.word_and(SHF_WRITE) != 0
        let target = unit.symbols[entry.symbol]
        if entry.symbol < unit.first_global {
          let local = input_local_target(object_index, target)
          if local != null and writable and kind != request.Exec {
            result.relative += [RelativeSpec(place_owner: object_index, place_section: section_index, place_offset: entry.offset, target: local ?? target, addend: entry.addend)]
          }
          continue
        }
        let name = target.name
        match decide(name, kind, sites, objects, import_set, wanted, applied, extra) {
          Relative => {
            if writable and kind != request.Exec {
              result.relative += [RelativeSpec(place_owner: object_index, place_section: section_index, place_offset: entry.offset, target: global_reference(name), addend: entry.addend)]
            }
          }
          Named => {
            if kind == request.Exec and name in promoted {
              ()
            } else if !writable {
              return Err(failure.unsupported(f"{unit.name}:({section.name}): text relocation"))
            } else {
              let key = canonical_name(name, libraries)
              result.named += [NamedSpec(place_owner: object_index, place_section: section_index, place_offset: entry.offset, kind: absolute, name: key, addend: entry.addend)]
              result.imports = add_unique(result.imports, key)
            }
          }
          Absent => ()
        }
        continue
      }
      if kind != request.Exec and meaning is relocation.Address and entry.symbol >= unit.first_global and entry.symbol < unit.symbols.len() {
        let target = unit.symbols[entry.symbol]
        let width = field_width(machine, entry.kind)
        let marker_only = width != null and width == 0
        if !marker_only and !(target.place is object.Absolute) and target.name not in sites and target.bind != abi.STB_WEAK and !call_through_plt(machine, entry.kind) {
          return Err(failure.unsupported(f"{unit.name}:({section.name}): relocation type {entry.kind} against undefined symbol {target.name} needs a copy relocation or -fPIC"))
        }
      }
      if meaning is relocation.Descriptor or meaning is relocation.ModuleSlot {
        if got_index < 0 { return Err(failure.malformed("<linker>", "thread-local relocation without a global offset table")) }
        let descriptor = meaning is relocation.Descriptor
        let key = if descriptor { got.descriptor_key(unit, object_index, entry.symbol) } else { got.module_key(unit, object_index, entry.symbol) }
        let first = slots.get(key) ?? -1
        if first < 0 { return Err(failure.malformed(unit.name, "thread-local relocation without a slot")) }
        let slot_key = f"{if descriptor { "d" } else { "m" }}:{first}"
        if slot_key not in seen_fixed {
          seen_fixed[slot_key] = true
          let offset = first * WORD_SIZE
          let symbol = unit.symbols[entry.symbol]
          if descriptor {
            var named = false
            if entry.symbol >= unit.first_global {
              match decide(symbol.name, kind, sites, objects, import_set, wanted, applied, extra) {
                Named => {
                  let key = canonical_name(symbol.name, libraries)
                  result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, kind: arm64.R_AARCH64_TLSDESC, name: key, addend: entry.addend)]
                  result.imports = add_unique(result.imports, key)
                  named = true
                }
                else => ()
              }
            }
            if !named {
              var target: object.Symbol? = null
              if entry.symbol < unit.first_global {
                target = input_local_target(object_index, symbol)
              } else if symbol.name in sites {
                target = global_reference(symbol.name)
              } else if symbol.place is object.Absolute {
                target = null
              }
              let constant = if target == null and entry.symbol < unit.first_global { symbol.value + entry.addend } else if target == null { entry.addend } else { 0 }
              result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, kind: arm64.R_AARCH64_TLSDESC, addend: constant, target: target)]
            }
          } else {
            result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, kind: amd64.R_X86_64_DTPMOD64, addend: 0)]
          }
        }
      }
    }
  }
  Ok(result)
}

pure build_relocations(machine: request.Machine, specs: Scan, objects_len: Int, dynindex: Map[Int]) -> Result[linker.Part, failure.LinkError] {
  let count = specs.relative.len() + specs.named.len() + specs.fixed.len()
  if count == 0 { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let absolute = relocpie.absolute_64(machine)
  let relative_kind = relocpie.relative(machine)
  var data_parts: List[Bytes] = []
  var symbols: List[object.Symbol] = []
  var known: Map[Int] = {}
  var fills: List[object.Relocation] = []
  var index = 0
  for spec in specs.relative {
    let info = pack.field(relative_kind, 8)?
    data_parts += [pack.padding(8)?, info, pack.padding(8)?]
    let place_key = f"p:{spec.place_owner}:{spec.place_section}"
    if place_key not in known {
      known[place_key] = symbols.len()
      symbols += [place_symbol(spec.place_owner, spec.place_section)]
    }
    fills += [object.Relocation(offset: index * RELA_SIZE, kind: absolute, symbol: known.get(place_key) ?? 0, addend: spec.place_offset)]
    let target_index = symbols.len()
    symbols += [spec.target]
    fills += [object.Relocation(offset: index * RELA_SIZE + 16, kind: absolute, symbol: target_index, addend: spec.addend)]
    index += 1
  }
  for spec in specs.named {
    let symbol_index = dynindex.get(spec.name) ?? -1
    if symbol_index < 0 { return Err(failure.malformed("<linker>", f"dynamic relocation against {spec.name}, which is not in .dynsym")) }
    let number = symbol_index * HIGH32 + spec.kind
    data_parts += [pack.padding(8)?, pack.field(number, 8)?, pack.word(spec.addend)]
    let place_key = f"p:{spec.place_owner}:{spec.place_section}"
    if place_key not in known {
      known[place_key] = symbols.len()
      symbols += [place_symbol(spec.place_owner, spec.place_section)]
    }
    fills += [object.Relocation(offset: index * RELA_SIZE, kind: absolute, symbol: known.get(place_key) ?? 0, addend: spec.place_offset)]
    index += 1
  }
  for spec in specs.fixed {
    let literal = if spec.target == null { spec.addend } else { 0 }
    data_parts += [pack.padding(8)?, pack.field(spec.kind, 8)?, pack.word(literal)]
    let place_key = f"p:{spec.place_owner}:{spec.place_section}"
    if place_key not in known {
      known[place_key] = symbols.len()
      symbols += [place_symbol(spec.place_owner, spec.place_section)]
    }
    fills += [object.Relocation(offset: index * RELA_SIZE, kind: absolute, symbol: known.get(place_key) ?? 0, addend: spec.place_offset)]
    if spec.target != null {
      let target_index = symbols.len()
      symbols += [spec.target ?? global_reference("")]
      fills += [object.Relocation(offset: index * RELA_SIZE + 16, kind: relocpie.tls_offset(machine), symbol: target_index, addend: spec.addend)]
    }
    index += 1
  }
  let data = bytes.concat(data_parts)
  Ok(linker.Part(
    sections: [object.Section(name: ".rela.dyn", kind: abi.SHT_RELA, flags: SHF_ALLOC, align: 8, entry_size: RELA_SIZE, size: data.len(), link: 0, info: 0, data: data)],
    symbols: symbols,
    relocations: [fills],
  ))
}

pure build_plt(names: List[Str], machine: request.Machine) -> linker.Part {
  if names.is_empty() { return linker.Part(sections: [], symbols: [], relocations: []) }
  let size = pltcode.HEADER_SIZE + names.len() * pltcode.ENTRY_SIZE
  var symbols: List[object.Symbol] = []
  for index, name in names {
    symbols += [object.Symbol(name: f"{version_base(name)}$plt", value: pltcode.entry_offset(index), size: 0, bind: abi.STB_LOCAL, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
    symbols += [object.Symbol(name: name, value: pltcode.entry_offset(index), size: 0, bind: abi.STB_GLOBAL, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
  }
  linker.Part(
    sections: [object.Section(name: ".plt", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC + SHF_EXECINSTR, align: 16, entry_size: 0, size: size, link: 0, info: 0, data: bytes.concat([pack.padding(size)?]))],
    symbols: symbols,
    relocations: [[]],
  )
}

pure build_got_plt(machine: request.Machine, count: Int) -> Result[linker.Part, failure.LinkError] {
  if count == 0 and machine != request.Amd64 { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let size = PLT_HEADER_SIZE + count * WORD_SIZE
  var symbols = [
    object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.ChunkStart(".dynamic")),
    object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.ChunkStart(".plt")),
  ]
  let absolute = relocpie.absolute_64(machine)
  var fills: List[object.Relocation] = [object.Relocation(offset: 0, kind: absolute, symbol: 0, addend: 0)]
  for index in range(count) {
    fills += [object.Relocation(offset: PLT_HEADER_SIZE + index * WORD_SIZE, kind: absolute, symbol: 1, addend: 0)]
  }
  Ok(linker.Part(
    sections: [object.Section(name: ".got.plt", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC + SHF_WRITE, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: bytes.concat([pack.padding(size)?]))],
    symbols: symbols,
    relocations: [fills],
  ))
}

pure build_rela_plt(machine: request.Machine, names: List[Str], gotplt_index: Int, objects_len: Int, dynindex: Map[Int]) -> Result[linker.Part, failure.LinkError] {
  if names.is_empty() { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let absolute = relocpie.absolute_64(machine)
  let jump = relocpie.jump_slot(machine)
  var data_parts: List[Bytes] = []
  var fills: List[object.Relocation] = []
  for index, name in names {
    let symbol_index = dynindex.get(name) ?? -1
    if symbol_index < 0 { return Err(failure.malformed("<linker>", f"procedure linkage table entry for {name}, which is not in .dynsym")) }
    let number = symbol_index * HIGH32 + jump
    data_parts += [pack.padding(8)?, pack.field(number, 8)?, pack.word(0)]
    fills += [object.Relocation(offset: index * RELA_SIZE, kind: absolute, symbol: 0, addend: PLT_HEADER_SIZE + index * WORD_SIZE)]
  }
  let data = bytes.concat(data_parts)
  let place = place_symbol(objects_len, gotplt_index)
  Ok(linker.Part(
    sections: [object.Section(name: ".rela.plt", kind: abi.SHT_RELA, flags: SHF_ALLOC, align: 8, entry_size: RELA_SIZE, size: data.len(), link: 0, info: 0, data: data)],
    symbols: [place],
    relocations: [fills],
  ))
}

## The parts to add after the base linker object for a dynamic PIE or shared library. objects.len() is the final linker
## object's index, and the base object's section indices stay the same in the joined object.
export pure parts(objects: List[object.Object], base: object.Object, sites: Map[plan.Site], machine: request.Machine, wanted: request.Request, libraries: List[inputs.DynamicInput], slots: Map[Int], applied: versioning.Applied? = null, extra: List[object.Symbol] = []) -> Result[List[linker.Part], failure.LinkError] {
  let kind = wanted.output_kind
  let objects_len = objects.len()
  let import_set = external_names(objects, libraries, kind)
  let got_index = got_section(base)
  var extra_map: Map[object.Symbol] = {}
  for symbol in extra { extra_map[symbol.name] = symbol }
  let plan = plan_imports(objects, sites, extra_map, import_set, libraries, machine, wanted)?
  var names = plt_names(objects, sites, extra_map, import_set, machine, libraries)
  for name in plan.canonical {
    if name not in names { names += [name] }
  }
  var scan = scan_got(Scan(relative: [], named: [], fixed: [], imports: []), base, got_index, machine, kind, sites, objects, import_set, plan.promoted, extra_map, objects_len, wanted, applied, libraries)
  var object_index = 0
  while object_index < objects_len {
    scan = scan_objects(scan, objects, object_index, machine, kind, sites, import_set, plan.promoted, extra_map, slots, got_index, objects_len, wanted, applied, libraries)?
    object_index += 1
  }
  var exports: List[Export] = []
  if kind == request.Shared or kind == request.Pie or kind == request.Exec {
    exports = exports_of(objects, sites, wanted, applied, kind)
    var seen: Map[Bool] = {}
    for item in exports { seen[item.name] = true }
    if kind == request.Exec {
      for entry in plan.exports {
        if entry.name in seen { continue }
        seen[entry.name] = true
        exports += [entry]
      }
    }
    for symbol in extra {
      if !bindable(symbol) or symbol.place is object.Undefined or symbol.place is object.Common { continue }
      var take = kind == request.Shared or wanted.export_dynamic
      if let settings = applied {
        if settings.listed.get(symbol.name) ?? false { take = true }
      }
      if !take { continue }
      if symbol.name in seen { continue }
      seen[symbol.name] = true
      exports += [Export(name: symbol.name, symbol: symbol)]
    }
  }
  var exported_names: Map[Bool] = {}
  for entry in exports { exported_names[entry.name] = true }
  var imports: List[Str] = []
  for name in names + scan.imports {
    if name not in sites and name not in extra_map and name not in exported_names and name not in imports { imports += [name] }
  }
  let needed = sonames(libraries)
  var tail_strings: List[Str] = []
  for name in needed { tail_strings += [name] }
  let runpath_string = wanted.rpaths.join(":")
  if !wanted.rpaths.is_empty() { tail_strings += [runpath_string] }
  let soname_value = wanted.soname ?? ""
  if soname_value != "" { tail_strings += [soname_value] }
  let tables = build_tables(objects, machine, wanted, libraries, sites, imports, exports, tail_strings, applied)?
  let dynindex = tables.dynindex
  let dynstr = tables.dynstr
  var extras: List[linker.Part] = []
  var next_section = base.sections.len()
  var interp: List[linker.Part] = []
  if wanted.dynamic_linker != null {
    let linker_path = wanted.dynamic_linker ?? ""
    let data = bytes.concat([bytes.from_text(linker_path), b"\0"])
    let part = linker.Part(
      sections: [object.Section(name: ".interp", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC, align: 1, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)],
      symbols: [], relocations: [[]],
    )
    extras += [part]
    next_section += 1
  }
  for part in tables.parts {
    extras += [part]
    next_section += part.sections.len()
  }
  var copy_section = -1
  if !plan.symbols.is_empty() {
    let copy_part = linker.Part(
      sections: [object.Section(name: ".copyrel", kind: abi.SHT_NOBITS, flags: SHF_ALLOC + SHF_WRITE, align: plan.align, entry_size: 0, size: plan.size, link: 0, info: 0, data: b"")],
      symbols: plan.symbols,
      relocations: [[]],
    )
    copy_section = next_section
    extras += [copy_part]
    next_section += 1
    for copy in plan.copies {
      scan.named += [NamedSpec(place_owner: objects_len, place_section: copy_section, place_offset: copy.offset, kind: relocpie.copy(machine), name: copy.name, addend: 0)]
    }
  }
  let plt_part = build_plt(names, machine)
  var plt_aliases: List[object.Symbol] = []
  var name_at: Map[Int] = {}
  for index, name in names { name_at[name] = index }
  if kind == request.Exec {
    for alias in plan.aliases {
      let key = plan.alias_of.get(alias) ?? ""
      if let Ok(index) = name_at.get(key) {
        plt_aliases += [object.Symbol(name: alias, value: pltcode.entry_offset(index), size: 0, bind: abi.STB_GLOBAL, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
      }
    }
  }
  var gotplt_index = -1
  if !names.is_empty() {
    let base_symbols = if plt_aliases.is_empty() { plt_part.symbols } else { plt_part.symbols + plt_aliases }
    let named_plt = if "_PROCEDURE_LINKAGE_TABLE_" in sites {
      {...plt_part, symbols: base_symbols}
    } else {
      {...plt_part, symbols: base_symbols + [object.Symbol(name: "_PROCEDURE_LINKAGE_TABLE_", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: object.InSection(0))]}
    }
    extras += [named_plt]
    next_section += 1
  } else if "_PROCEDURE_LINKAGE_TABLE_" not in sites {
    extras += [linker.Part(sections: [], symbols: [object.Symbol(name: "_PROCEDURE_LINKAGE_TABLE_", value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: object.Absolute)], relocations: [])]
  }
  if !names.is_empty() or machine == request.Amd64 {
    let gotplt = build_got_plt(machine, names.len())?
    gotplt_index = next_section
    extras += [gotplt]
    next_section += 1
  }
  if !names.is_empty() {
    let rela_plt = build_rela_plt(machine, names, gotplt_index, objects_len, dynindex)?
    extras += [rela_plt]
    next_section += 1
  }
  let rela_dyn = build_relocations(machine, scan, objects_len, dynindex)?
  let rela_count = scan.relative.len() + scan.named.len() + scan.fixed.len()
  if rela_count > 0 {
    extras += [rela_dyn]
    next_section += 1
  }
  let needed_offsets = [strtab.offset(dynstr, name) for name in needed]
  let soname_offset = if soname_value != "" { strtab.offset(dynstr, soname_value) } else { null }
  let runpath_tag = if wanted.rpaths.is_empty() { null } else if wanted.enable_new_dtags { 29 } else { 15 }
  let runpath_offset = if wanted.rpaths.is_empty() { null } else { strtab.offset(dynstr, runpath_string) }
  let facts = dynsec.LinkFacts(
    needed: needed_offsets,
    soname: soname_offset,
    runpath_tag: runpath_tag,
    runpath: runpath_offset,
    rela_count: rela_count,
    relative_count: scan.relative.len(),
    plt_count: names.len(),
    hash: wanted.hash_style == null or wanted.hash_style == request.HashBoth or wanted.hash_style == request.HashSysv,
    gnu_hash: wanted.hash_style == null or wanted.hash_style == request.HashBoth or wanted.hash_style == request.HashGnu,
    got_plt: !names.is_empty(),
    init: "_init" in sites,
    fini: "_fini" in sites,
    now: wanted.z_now ?? false,
    pie: kind == request.Pie,
    debug: kind is request.Pie or kind is request.Exec,
    spare: wanted.spare_dynamic_tags,
    versym: tables.versym,
    verneed: tables.verneed_count,
    verdef: tables.verdef_count,
  )
  let dynamic = dynsec.part(dynsec.link_entries(facts), machine, "_DYNAMIC" in sites)?
  extras += [dynamic]
  Ok(extras)
}
