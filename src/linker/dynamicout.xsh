##! The tables of a dynamic output: the interpreter, dynamic symbols and strings, hash tables, the procedure linkage
##! table and its words, the dynamic relocations and the dynamic section. Layout follows the donor's chunks (MIT, mold).

use src.contracts.abi
use src.contracts.failure
use src.elf.names as elfn
use src.contracts.linker
use src.contracts.object
use src.contracts.plan
use src.contracts.relocation
use src.contracts.request
use src.dynamic.hash as hashes
use src.dynamic.plt as pltcode
use src.dynamic.relr as packed
use src.dynamic.versions as vtable
use src.elf.shared as elfshared
use src.emit.pack
use src.emit.strtab
use src.io.inputs as inputs
use src.layout.arrange
use src.layout.placement
use src.layout.segments as segs
use src.layout.tls as thread
use src.linker.dynamic as dynsec
use src.linker.ehframe
use src.linker.got
use src.linker.versioning
use src.reloc.amd64
use src.reloc.arm64
use src.reloc.pie as relocpie
use src.version.names as symnames

const STV_INTERNAL = 1
const STV_HIDDEN = 2
const STV_PROTECTED = 3
const STT_FUNC = 2
const STT_GNU_IFUNC = 10
const SHT_HASH = 5
const SHT_DYNSYM = 11
const SHT_GNU_HASH = 1879048182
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
const SHT_RELR = 19
const SHT_ANDROID_RELA = 1610612738
const SHT_ANDROID_RELR = 1879047936

## Whether an undefined weak reference becomes a dynamic symbol: by default for a shared library, or when
## `-z dynamic-undefined-weak` asks for it.
export pure promotes_weak(wanted: request.Request, kind: request.OutputKind) -> Bool {
  if let asked = wanted.z_dynamic_undefined_weak { return asked }
  kind == request.Shared
}

## The global names a reference may leave undefined: every public definition of a shared library, and for a shared
## output every undefined name its objects mention, which the loader resolves. Undefined weak names join when
## promotes_weak asks for them and they are not hidden. live names the globals that survived --gc-sections, if it ran.
export pure external_names(objects: List[object.Object], libraries: List[inputs.DynamicInput], kind: request.OutputKind, promote_weak: Bool? = null, live: Map[Bool]? = null) -> Map[Bool] {
  let promote = promote_weak ?? (kind == request.Shared)
  var names: Map[Bool] = {}
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined { continue }
      if symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      if symbol.bind != abi.STB_GLOBAL and symbol.bind != abi.STB_WEAK { continue }
      let name = symnames.base(symbol.name)
      if symbol.version == "" {
        names[name] = true
      } else {
        names[name + "@" + symbol.version] = true
        if symbol.default_version { names[name] = true }
      }
    }
  }
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if !object.symbol_undefined(table, index) { continue }
      let visibility = object.symbol_visibility(table, index)
      if visibility == STV_INTERNAL or visibility == STV_HIDDEN { continue }
      let weak = object.symbol_bind(table, index) == abi.STB_WEAK
      if weak and !promote { continue }
      if kind != request.Shared and !weak { continue }
      let key = symnames.symbol_key_at(table, index)
      if let marks = live {
        if key not in marks { continue }
      }
      names[key] = true
    }
  }
  names
}

pure is_function_kind(kind: Int) -> Bool {
  kind == STT_FUNC or kind == STT_GNU_IFUNC
}

pure is_function(symbol: object.Symbol) -> Bool {
  is_function_kind(symbol.kind)
}

pure bindable_codes(bind_code: Int, visibility: Int) -> Bool {
  let globally_visible = visibility == 0 or visibility == STV_PROTECTED
  (bind_code == abi.STB_GLOBAL or bind_code == abi.STB_WEAK) and globally_visible
}

## Whether a symbol's binding and visibility allow another module to bind it.
export pure bindable(symbol: object.Symbol) -> Bool {
  bindable_codes(symbol.bind, symbol.visibility)
}

## Whether the columnar symbol's binding and visibility allow another module to bind it.
export pure bindable_at(table: object.SymbolColumns, index: Int) -> Bool {
  bindable_codes(object.symbol_bind(table, index), object.symbol_visibility(table, index))
}

pure protected_by_bsymbolic_codes(kind: Int, bind_code: Int, wanted: request.Request) -> Bool {
  match wanted.bsymbolic {
    request.BindNone => false
    request.BindAll => true
    request.BindFunctions => is_function_kind(kind)
    request.BindNonWeak => bind_code != abi.STB_WEAK
    request.BindNonWeakFunctions => bind_code != abi.STB_WEAK and is_function_kind(kind)
  }
}

pure is_protected_codes(kind: Int, bind_code: Int, visibility: Int, wanted: request.Request) -> Bool {
  visibility == STV_PROTECTED or protected_by_bsymbolic_codes(kind, bind_code, wanted)
}

pure preemptible_codes(globally_bindable: Bool, kind: Int, bind_code: Int, visibility: Int, wanted: request.Request, applied: versioning.Applied?, name: Str) -> Bool {
  if !globally_bindable { return false }
  var listed = false
  if let settings = applied {
    if settings.localized.get(name) ?? false { return false }
    listed = settings.listed.get(name) ?? false
    if let Ok(exported) = settings.exported.get(name) {
      if !exported { return false }
      if is_protected_codes(kind, bind_code, visibility, wanted) and !listed { return false }
      return true
    }
  }
  !is_protected_codes(kind, bind_code, visibility, wanted) or listed
}

## Whether a definition can be interposed by another module at run time.
export pure preemptible(symbol: object.Symbol, wanted: request.Request, applied: versioning.Applied?, name: Str) -> Bool {
  preemptible_codes(bindable(symbol), symbol.kind, symbol.bind, symbol.visibility, wanted, applied, name)
}

## Whether a columnar definition can be interposed by another module at run time.
export pure preemptible_at(table: object.SymbolColumns, index: Int, wanted: request.Request, applied: versioning.Applied?, name: Str) -> Bool {
  preemptible_codes(bindable_at(table, index), object.symbol_kind(table, index), object.symbol_bind(table, index), object.symbol_visibility(table, index), wanted, applied, name)
}

## Whether a defined symbol is visible to other modules in this output.
export pure exported_symbol(symbol: object.Symbol, kind: request.OutputKind, applied: versioning.Applied?, name: Str) -> Bool {
  if !bindable(symbol) { return false }
  if symbol.place is object.Undefined or symbol.place is object.Common or symbol.place is object.Absolute { return false }
  if let settings = applied { return settings.exported.get(name) ?? false }
  kind == request.Shared
}

## Whether a columnar defined symbol is visible to other modules in this output.
export pure exported_symbol_at(table: object.SymbolColumns, index: Int, kind: request.OutputKind, applied: versioning.Applied?, name: Str) -> Bool {
  if !bindable_at(table, index) { return false }
  if object.symbol_undefined(table, index) or object.symbol_common(table, index) or object.symbol_absolute(table, index) { return false }
  if let settings = applied { return settings.exported.get(name) ?? false }
  kind == request.Shared
}

## One symbol exported in .dynsym: its name, the input or linker symbol it describes, and its version binding.
export type Export = {name: Str, symbol: object.Symbol, binding: vtable.Binding? = null}

pure exports_of(objects: List[object.Object], sites: Map[plan.Site], wanted: request.Request, applied: versioning.Applied?, kind: request.OutputKind) -> List[Export] {
  var result: List[Export] = []
  for object_index, unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if !bindable_at(table, index) { continue }
      if object.symbol_undefined(table, index) or object.symbol_common(table, index) or object.symbol_absolute(table, index) { continue }
      let name = table.names[index]
      if let Ok(site) = sites.get(name) {
        if site.object != object_index or site.symbol != index { continue }
        if exported_symbol_at(table, index, kind, applied, name) { result += [Export(name: name, symbol: object.symbol_at(table, index))] }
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

pure plt_names(objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], import_set: Map[Bool], machine: request.Machine, kind: request.OutputKind, wanted: request.Request, applied: versioning.Applied?) -> List[Str] {
  var seen: Map[Bool] = {}
  var names: List[Str] = []
  for unit in objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(SHF_ALLOC) == 0 { continue }
      let relocations = unit.relocations[section_index]
      let entry_kinds = relocations.kinds
      let entry_symbols = relocations.symbols
      let symbol_table = unit.symbols
      for entry_index in range(object.relocation_count(relocations)) {
        if !call_through_plt(machine, entry_kinds[entry_index]) { continue }
        let symbol_index = entry_symbols[entry_index]
        if symbol_index < unit.first_global { continue }
        let name = symbol_table.names[symbol_index]
        if name in extra { continue }
        var needed = false
        if let Ok(site) = sites.get(name) {
          let target_table = objects[site.object].symbols
          needed = kind == request.Shared and object.symbol_visibility(target_table, site.symbol) != STV_PROTECTED and preemptible_at(target_table, site.symbol, wanted, applied, name)
        } else if name in import_set {
          needed = true
        }
        if !needed { continue }
        if name not in seen {
          seen[name] = true
          names += [name]
        }
      }
    }
  }
  names
}

## Warning lines for absolute addresses in read-only sections of a dynamic output.
export pure textrel_warnings(objects: List[object.Object], machine: request.Machine, kind: request.OutputKind) -> List[Str] {
  if kind != request.Pie and kind != request.Shared { return [] }
  let absolute = relocpie.absolute_64(machine)
  var lines: List[Str] = []
  for unit in objects {
    let symbol_table = unit.symbols
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(SHF_ALLOC) == 0 { continue }
      if section.flags.word_and(abi.SHF_WRITE) != 0 or section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
      let relocations = unit.relocations[section_index]
      let entry_kinds = relocations.kinds
      let entry_symbols = relocations.symbols
      let entry_offsets = relocations.offsets
      for entry_index in range(object.relocation_count(relocations)) {
        if entry_kinds[entry_index] != absolute { continue }
        let symbol_index = entry_symbols[entry_index]
        if object.symbol_absolute(symbol_table, symbol_index) { continue }
        let symbol_name = symbol_table.names[symbol_index]
        let name = if symbol_name == "" { section.name } else { symbol_name }
        lines += [f"{unit.name}:({section.name}+{entry_offsets[entry_index]}): relocation against symbol `{name}' in read-only section"]
      }
    }
  }
  lines
}

# One dynamic relocation whose target has no name: a module identifier or a thread-local descriptor.
type FixedSpec = {place_owner: Int, place_section: Int, place_offset: Int, kind: Int, addend: Int, target: object.Symbol? = null}

# One relocatable place whose contents become the load address plus a linked address.
type RelativeSpec = {place_owner: Int, place_section: Int, place_offset: Int, target: object.Symbol, addend: Int}

# One dynamic relocation that names a dynamic symbol.
type NamedSpec = {place_owner: Int, place_section: Int, place_offset: Int, kind: Int, name: Str, addend: Int}

pure local_target(table: object.SymbolColumns, index: Int) -> object.Symbol? {
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_ABSOLUTE { return null }
  if tag == object.PLACE_UNDEFINED { return null }
  if tag == object.PLACE_COMMON { return null }
  object.Symbol(name: "", value: table.values[index], size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.symbol_place(table, index))
}

pure input_local_target(unit_index: Int, table: object.SymbolColumns, index: Int) -> object.Symbol? {
  let value = table.values[index]
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    return object.Symbol(name: "", value: value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(unit_index, table.sections[index]))
  }
  if tag == object.PLACE_IN_OBJECT {
    let owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return object.Symbol(name: "", value: value, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(owner, section))
  }
  null
}

pure global_reference(name: Str) -> object.Symbol {
  object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)
}

pure relative_output(kind: request.OutputKind) -> Bool {
  kind == request.Pie or kind == request.Shared
}

pure pcrel_reference(machine: request.Machine, kind: Int) -> Bool {
  match machine {
    request.Amd64 => kind in AMD64_PCREL
    request.Arm64 => kind in ARM64_PCREL
  }
}

# Whether a name resolves to a fixed absolute address in a position-independent output.
pure absolute_reference(name: Str, target: object.Symbol, sites: Map[plan.Site], objects: List[object.Object], extra: Map[object.Symbol]) -> Bool {
  if target.place is object.Absolute { return true }
  if let Ok(site) = sites.get(name) { return object.symbol_absolute(objects[site.object].symbols, site.symbol) }
  if let Ok(known) = extra.get(name) { return known.place is object.Absolute }
  false
}

pure function_kind(kind: Int) -> Bool {
  kind == STT_FUNC or kind == STT_GNU_IFUNC
}

pure reference_version(name: Str) -> Str {
  let suffix = symnames.suffix(name)
  if suffix == "" or suffix == "@" { return "" }
  if suffix.starts_with("@@") { return suffix.byte_slice(2) }
  suffix.byte_slice(1)
}

pure library_binding(input: inputs.DynamicInput, symbol: elfshared.Symbol) -> vtable.Binding {
  if symbol.version_index > 1 {
    vtable.Needed(versioning.library_name(input), symbol.version, symbol.version_index)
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
  relro_symbols: List[object.Symbol] = [],
  relro_copies: List[CopyAlloc] = [],
  relro_size: Int = 0,
  relro_align: Int = 1,
}

pure library_symbol(name: Str, libraries: List[inputs.DynamicInput]) -> LibrarySymbol? {
  let base = symnames.base(name)
  let version = reference_version(name)
  for input in libraries {
    for symbol in input.library.symbols {
      if symbol.undefined or symbol.visibility == STV_INTERNAL or symbol.visibility == STV_HIDDEN { continue }
      if symbol.name != base { continue }
      let matched = if version == "" { symbol.version == "" or symbol.default_version } else { symbol.version == version }
      if !matched { continue }
      if symbol.bind != abi.STB_GLOBAL and symbol.bind != abi.STB_WEAK { continue }
      return LibrarySymbol(input: input, symbol: symbol)
    }
  }
  null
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

pure import_key(target: versioning.ImportBinding) -> Str {
  match target.binding {
    vtable.Needed(_, version, _) => f"{target.name}@{version}"
    else => target.name
  }
}

## The imported functions that CIE records name, which an unwinder calls indirectly: canonical PLT entries of a
## position-dependent executable, and plain PLT entries of a position-independent output.
export type CieImports = {keys: List[Str], plt_entries: List[Str], promoted: List[Str], exports: List[Export]}

## The imported functions that .eh_frame CIE records name, classified for the output kind.
export pure cie_imports(sections: List[object.Section], symbols: object.SymbolColumns, relocations: List[object.RelocationColumns], objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], import_set: Map[Bool], libraries: List[inputs.DynamicInput], kind: request.OutputKind) -> Result[CieImports, failure.LinkError] {
  var keys: List[Str] = []
  var plt_entries: List[Str] = []
  var promoted: List[Str] = []
  var exports: List[Export] = []
  if kind != request.Exec and kind != request.Pie and kind != request.Shared { return Ok(CieImports(keys: keys, plt_entries: plt_entries, promoted: promoted, exports: exports)) }
  var names: List[Str] = []
  for section_index, section in sections {
    if section.name != ehframe.SECTION_NAME or section.kind == abi.SHT_NULL { continue }
    let entries = relocations[section_index]
    let entry_count = object.relocation_count(entries)
    if entry_count == 0 { continue }
    let entry_offsets = entries.offsets
    let entry_symbols = entries.symbols
    let symbol_count = object.symbol_count(symbols)
    let parsed = ehframe.frames("<linker>", section.data)?
    for frame in parsed {
      if !frame.is_cie { continue }
      let end = frame.offset + frame.size
      for entry_index in range(entry_count) {
        if entry_offsets[entry_index] < frame.offset or entry_offsets[entry_index] >= end { continue }
        let symbol_index = entry_symbols[entry_index]
        if symbol_index < 0 or symbol_index >= symbol_count { continue }
        let symbol_name = symbols.names[symbol_index]
        if symbol_name.is_empty() or !object.symbol_undefined(symbols, symbol_index) { continue }
        if symbol_name in sites or symbol_name in extra or symbol_name not in import_set { continue }
        if symbol_name not in names { names += [symbol_name] }
      }
    }
  }
  for name in names {
    guard let source = library_symbol(name, libraries) else { continue }
    if !function_kind(source.symbol.kind) { continue }
    let resolved = versioning.resolve_import(name, libraries, objects)
    if resolved.library == null { continue }
    let key = import_key(resolved)
    if kind == request.Exec {
      if key not in keys { keys += [key] }
      if key not in promoted { promoted += [key] }
      if name not in promoted { promoted += [name] }
      let export_symbol = object.Symbol(name: key, value: 0, size: 0, bind: source.symbol.bind, kind: source.symbol.kind, visibility: 0, place: object.Undefined, variant_pcs: source.symbol.variant_pcs)
      exports += [Export(name: key, symbol: export_symbol, binding: resolved.binding)]
    } else if name not in plt_entries {
      plt_entries += [name]
    }
  }
  Ok(CieImports(keys: keys, plt_entries: plt_entries, promoted: promoted, exports: exports))
}

pure plan_imports(objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], import_set: Map[Bool], libraries: List[inputs.DynamicInput], import_index: versioning.ImportIndex, machine: request.Machine, wanted: request.Request) -> Result[ImportPlan, failure.LinkError] {
  let empty = ImportPlan(symbols: [], exports: [], promoted: {}, canonical: [], copies: [], size: 0, align: 1, aliases: [], alias_of: {})
  if wanted.output_kind != request.Exec and wanted.output_kind != request.Pie { return Ok(empty) }
  var aliases: List[Str] = []
  var alias_of: Map[Str] = {}
  var seen_alias: Map[Bool] = {}
  for unit in objects {
    let table = unit.symbols
    for index in range(unit.first_global, object.symbol_count(table)) {
      if !object.symbol_undefined(table, index) { continue }
      let name = table.names[index]
      if name in sites or name in extra or name not in import_set or name in seen_alias { continue }
      seen_alias[name] = true
      let target = versioning.resolve_import_indexed(import_index, name)
      if target.library == null { continue }
      let key = import_key(target)
      if key != name {
        aliases += [name]
        alias_of[name] = key
      }
    }
  }
  var symbols: List[object.Symbol] = []
  var relro_symbols: List[object.Symbol] = []
  var exports: List[Export] = []
  var promoted: Map[Bool] = {}
  var canonical: List[Str] = []
  var copies: List[CopyAlloc] = []
  var relro_copies: List[CopyAlloc] = []
  var handled: Map[Bool] = {}
  var size = 0
  var widest = 1
  var relro_size = 0
  var relro_widest = 1
  let relro_enabled = (wanted.z_relro ?? true) and !wanted.nmagic and !wanted.omagic
  let absolute = relocpie.absolute_64(machine)
  for unit in objects {
    for section_index, section in unit.sections {
      if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      if section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
      let read_only = section.flags.word_and(SHF_WRITE) == 0
      let symbol_table = unit.symbols
      let symbol_count = object.symbol_count(symbol_table)
      let relocations = unit.relocations[section_index]
      let entry_symbols = relocations.symbols
      let entry_kinds = relocations.kinds
      for entry_index in range(object.relocation_count(relocations)) {
        let symbol_index = entry_symbols[entry_index]
        if symbol_index < unit.first_global or symbol_index >= symbol_count { continue }
        let name = symbol_table.names[symbol_index]
        if name in sites or name in extra or name not in import_set or name in handled { continue }
        if !object.symbol_undefined(symbol_table, symbol_index) { continue }
        let kind_code = entry_kinds[entry_index]
        let meaning = got.reference(machine, kind_code)
        if !(meaning is relocation.Address) and !(meaning is relocation.GotOffset) { continue }
        let triggered = if wanted.output_kind == request.Pie {
          pcrel_reference(machine, kind_code) or meaning is relocation.GotOffset
        } else {
          pcrel_reference(machine, kind_code) or meaning is relocation.GotOffset or relocpie.narrow_absolute(machine, kind_code) != null or (kind_code == absolute and read_only)
        }
        if !triggered { continue }
        let resolved = versioning.resolve_import_indexed(import_index, name)
        if resolved.library == null {
          let needs_copy = pcrel_reference(machine, kind_code) or meaning is relocation.GotOffset or relocpie.narrow_absolute(machine, kind_code) != null
          if object.symbol_bind(symbol_table, symbol_index) == abi.STB_WEAK and !function_kind(object.symbol_kind(symbol_table, symbol_index)) and needs_copy and !linker_defined(name) {
            return Err(failure.LinkError.Usage(message: f"{unit.name}: cannot create a copy relocation for {name}; recompile with -fPIE or -fPIC"))
          }
          continue
        }
        let key = import_key(resolved)
        if key in handled { continue }
        handled[key] = true
        handled[name] = true
        guard let found = library_symbol(name, libraries) else { continue }
        let input = found.input
        let source = found.symbol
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
          let export_symbol = object.Symbol(name: key, value: 0, size: 0, bind: source.bind, kind: source.kind, visibility: 0, place: object.Undefined, variant_pcs: source.variant_pcs)
          exports += [Export(name: key, symbol: export_symbol, binding: resolved.binding)]
        } else {
          if source.visibility == STV_PROTECTED {
            return Err(failure.LinkError.Usage(message: f"{input.path}: cannot create a copy relocation for protected symbol '{source.name}'; recompile with -fPIC"))
          }
          if !wanted.z_copyreloc {
            return Err(failure.LinkError.Usage(message: f"-z nocopyreloc: {input.path}: cannot create a copy relocation for symbol '{source.name}'; recompile with -fPIC"))
          }
          let alignment = if source.align > 0 { source.align } else { 1 }
          let relro = relro_enabled and source.readonly
          var offset = 0
          if relro {
            offset = (relro_size + alignment - 1) / alignment * alignment
            relro_size = offset + source.size
            if alignment > relro_widest { relro_widest = alignment }
            relro_copies += [CopyAlloc(name: key, offset: offset)]
          } else {
            offset = (size + alignment - 1) / alignment * alignment
            size = offset + source.size
            if alignment > widest { widest = alignment }
            copies += [CopyAlloc(name: key, offset: offset)]
          }
          for item in names_for_key {
            handled[item] = true
            promoted[item] = true
            let placed = object.Symbol(name: item, value: offset, size: source.size, bind: source.bind, kind: source.kind, visibility: 0, place: object.InSection(0), variant_pcs: source.variant_pcs)
            if relro { relro_symbols += [placed] } else { symbols += [placed] }
          }
          exports += [Export(name: key, symbol: object.Symbol(name: key, value: 0, size: source.size, bind: source.bind, kind: source.kind, visibility: 0, place: object.Undefined, variant_pcs: source.variant_pcs), binding: resolved.binding)]
          for alias in alias_cluster(input, source) {
            if alias.name == source.name or alias.name in handled or alias.name in sites { continue }
            if alias.name in handled { continue }
            handled[alias.name] = true
            promoted[alias.name] = true
            let placed = object.Symbol(name: alias.name, value: offset, size: alias.size, bind: alias.bind, kind: alias.kind, visibility: 0, place: object.InSection(0), variant_pcs: alias.variant_pcs)
            if relro { relro_symbols += [placed] } else { symbols += [placed] }
            exports += [Export(name: alias.name, symbol: object.Symbol(name: alias.name, value: 0, size: alias.size, bind: alias.bind, kind: alias.kind, visibility: 0, place: object.Undefined, variant_pcs: alias.variant_pcs), binding: library_binding(input, alias))]
          }
        }
      }
    }
  }
  Ok(ImportPlan(symbols: symbols, exports: exports, promoted: promoted, canonical: canonical, copies: copies, size: size, align: widest, aliases: aliases, alias_of: alias_of, relro_symbols: relro_symbols, relro_copies: relro_copies, relro_size: relro_size, relro_align: relro_widest))
}

enum TargetDecision { Relative, Named, Absent }

pure decide(name: Str, kind: request.OutputKind, sites: Map[plan.Site], objects: List[object.Object], import_set: Map[Bool], wanted: request.Request, applied: versioning.Applied?, extra: Map[object.Symbol]) -> TargetDecision {
  if let Ok(site) = sites.get(name) {
    let table = objects[site.object].symbols
    if kind == request.Shared and preemptible_at(table, site.symbol, wanted, applied, name) { return Named }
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

pure has_tp_slot(slots: Map[Int]) -> Bool {
  for {key, value: _} in slots {
    if key.starts_with("t:") { return true }
  }
  false
}

pure plt_variant_pcs(machine: request.Machine, names: List[Str], sites: Map[plan.Site], objects: List[object.Object], import_index: versioning.ImportIndex, extra: Map[object.Symbol]) -> Bool {
  if !(machine is request.Arm64) { return false }
  for name in names {
    if let Ok(site) = sites.get(name) {
      if object.symbol_variant_pcs(objects[site.object].symbols, site.symbol) { return true }
    } else if let Ok(symbol) = extra.get(name) {
      if symbol.variant_pcs { return true }
    } else if versioning.resolve_import_indexed(import_index, name).variant_pcs {
      return true
    }
  }
  false
}

pure sonames(libraries: List[inputs.DynamicInput]) -> List[Str] {
  var seen: Map[Bool] = {}
  var names: List[Str] = []
  for input in libraries {
    let name = versioning.library_name(input)
    if name not in seen {
      seen[name] = true
      names += [name]
    }
  }
  names
}

type DynEntry = {name: Str, key: Str, info: Int, other: Int, size: Int, defined: Bool, binding: vtable.Binding}

pure other_byte(machine: request.Machine, visibility: Int, variant_pcs: Bool) -> Int {
  if machine is request.Arm64 and variant_pcs { visibility.word_or(128) } else { visibility }
}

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

pure build_tables(objects: List[object.Object], machine: request.Machine, wanted: request.Request, libraries: List[inputs.DynamicInput], import_index: versioning.ImportIndex, sites: Map[plan.Site], import_names: List[Str], exports: List[Export], strings_tail: List[Str], applied: versioning.Applied?) -> Result[Tables, failure.LinkError] {
  var entries: List[DynEntry] = []
  var bindings: List[vtable.Binding] = []
  var dynindex: Map[Int] = {}
  var import_positions: Map[Int] = {}
  for name in import_names {
    let target = versioning.resolve_import_indexed(import_index, name)
    var position = -1
    match import_positions.get(target.id) {
      Ok(known) => position = known
      Err(_) => {
        position = entries.len()
        import_positions[target.id] = position
        entries += [DynEntry(name: target.name, key: name, info: target.bind * 16 + target.kind, other: other_byte(machine, target.visibility, target.variant_pcs), size: 0, defined: false, binding: target.binding)]
        bindings += [target.binding]
      }
    }
    dynindex[name] = position + 1
  }
  let import_count = entries.len()
  let export_names = [symnames.base(entry.name) for entry in exports]
  let ordered_names = hashes.gnu_order_hashes(export_names)
  let order = ordered_names.order
  var exports_ordered: List[Export] = []
  for index in order { exports_ordered += [exports[index]] }
  for entry in exports_ordered {
    var binding = vtable.Plain
    if let settings = applied {
      match settings.version.get(entry.name) {
        Ok(version) => { binding = vtable.Defined(version, settings.hidden.get(entry.name) ?? false) }
        Err(_) => ()
      }
    }
    if entry.binding != null { binding = entry.binding ?? vtable.Plain }
    let position = entries.len()
    entries += [DynEntry(name: symnames.base(entry.name), key: entry.name, info: entry.symbol.bind * 16 + entry.symbol.kind, other: other_byte(machine, entry.symbol.visibility, entry.symbol.variant_pcs), size: entry.symbol.size, defined: true, binding: binding)]
    bindings += [binding]
    dynindex[entry.name] = position + 1
  }
  var definitions: List[Str] = []
  if let settings = applied { definitions = settings.definitions }
  var guarded: List[Str] = []
  if wanted.pack_dyn_relocs is request.PackRelr or wanted.pack_dyn_relocs is request.PackAndroidRelr {
    for input in libraries {
      let soname_value_entry = input.library.soname ?? input.path
      var glibc = soname_value_entry.starts_with("libc.so.")
      var glibc_version = false
      for symbol in input.library.symbols {
        if symbol.version.starts_with("GLIBC_2.") { glibc_version = true }
      }
      if glibc and glibc_version and soname_value_entry not in guarded { guarded += [soname_value_entry] }
    }
  }
  let version_plan = vtable.plan(vtable.Request(soname: versioning.verdef_base(wanted), definitions: definitions, guarded: guarded, symbols: bindings))?
  var strings: List[Str] = []
  for entry in entries { strings += [entry.name] }
  strings += strings_tail
  strings += version_plan.strings
  let table = strtab.build(strings)
  var offsets: Map[Int] = {}
  for name in version_plan.strings { offsets[name] = strtab.offset(table, name) }
  let encoded = vtable.encode(version_plan, offsets)?
  var dynsym_data_parts: List[Bytes] = [pack.padding(SYMBOL_SIZE)?]
  let zero_shndx = pack.field(0, 2)?
  let zero_value = pack.word(0)
  var dynsym_symbols: List[object.Symbol] = []
  var refs: Map[Int] = {}
  var fills: List[object.Relocation] = []
  for index, entry in entries {
    let name_offset = strtab.offset(table, entry.name)
    dynsym_data_parts += [
      pack.field(name_offset, 4)?, pack.field(entry.info, 1)?, pack.field(entry.other, 1)?, zero_shndx,
      zero_value, pack.field(entry.size, 8)?,
    ]
    if entry.defined {
      if entry.key not in refs {
        refs[entry.key] = dynsym_symbols.len()
        dynsym_symbols += [global_reference(entry.key)]
      }
      fills += [object.Relocation(offset: (index + 1) * SYMBOL_SIZE + 8, kind: relocpie.absolute_64(machine), symbol: refs[entry.key] ?? 0, addend: 0)]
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
  for entry in entries { sysv_names += [entry.name] }
  let style = wanted.hash_style ?? request.HashBoth
  if style == request.HashSysv or style == request.HashBoth {
    let sysv_data = hashes.sysv(sysv_names)?
    parts += [linker.Part(
      sections: [object.Section(name: ".hash", kind: SHT_HASH, flags: SHF_ALLOC, align: 4, entry_size: 4, size: sysv_data.len(), link: 0, info: 0, data: sysv_data)],
      symbols: [], relocations: [[]],
    )]
  }
  if style == request.HashGnu or style == request.HashBoth {
    let gnu_hashes = [ordered_names.hashes[index] for index in order]
    let gnu_data = hashes.gnu_hashed(gnu_hashes, 1 + import_count)?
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

# One refusal found while scanning a relocation.
type ScanIssue = {input: Str, section: Str, offset: Int, message: Str}

# Finds the dynamic relocations from the input objects and the base linker object, and the names they need.
type Scan = {
  relative: List[RelativeSpec],
  named: List[NamedSpec],
  fixed: List[FixedSpec],
  imports: List[Str],
  textrel: Bool = false,
  issues: List[ScanIssue] = [],
}

pure scan_got(scan: Scan, base: object.Object, got_index: Int, machine: request.Machine, kind: request.OutputKind, sites: Map[plan.Site], objects: List[object.Object], import_set: Map[Bool], promoted: Map[Bool], extra: Map[object.Symbol], objects_len: Int, wanted: request.Request, applied: versioning.Applied?) -> Scan {
  if got_index < 0 { return scan }
  var result = scan
  let absolute = relocpie.absolute_64(machine)
  let fills = base.relocations[got_index]
  let entry_kinds = fills.kinds
  let entry_offsets = fills.offsets
  let entry_symbols = fills.symbols
  let entry_addends = fills.addends
  let symbol_table = base.symbols
  for entry_index in range(object.relocation_count(fills)) {
    if entry_kinds[entry_index] != absolute { continue }
    let symbol_index = entry_symbols[entry_index]
    let offset = entry_offsets[entry_index]
    let addend = entry_addends[entry_index]
    if symbol_index < base.first_global {
      let local = local_target(symbol_table, symbol_index)
      let relative = relative_output(kind)
      if relative {
        if let target_symbol = local {
          result.relative += [RelativeSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, target: target_symbol, addend: addend)]
        }
      }
      continue
    }
    let name = symbol_table.names[symbol_index]
    if kind == request.Exec and name in promoted { continue }
    match decide(name, kind, sites, objects, import_set, wanted, applied, extra) {
      Relative => {
        if relative_output(kind) {
          result.relative += [RelativeSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, target: global_reference(name), addend: addend)]
        }
      }
      Named => {
        result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: offset, kind: relocpie.glob_dat(machine), name: name, addend: 0)]
        result.imports = add_unique(result.imports, name)
      }
      Absent => ()
    }
  }
  result
}

pure is_absolute_at(sites: Map[plan.Site], objects: List[object.Object], extra: Map[object.Symbol], table: object.SymbolColumns, index: Int) -> Bool {
  if object.symbol_absolute(table, index) { return true }
  if object.symbol_undefined(table, index) {
    let name = table.names[index]
    if let Ok(site) = sites.get(name) { return object.symbol_absolute(objects[site.object].symbols, site.symbol) }
    if let Ok(defined) = extra.get(name) { return defined.place is object.Absolute }
  }
  false
}

const HEX_DIGITS = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]

pure hex(number: Int) -> Str {
  if number < 16 { return HEX_DIGITS[number] }
  hex(number / 16) + HEX_DIGITS[number % 16]
}

pure textrel_error(unit: object.Object, section: object.Section, offset: Int, name: Str) -> failure.LinkError {
  failure.LinkError.Report(lines: [f"{unit.name}:({section.name}+{offset}): relocation at offset 0x{hex(offset)} against symbol `{name}' can not be used; recompile with -fPIC"])
}

pure linker_defined(name: Str) -> Bool {
  name == "_DYNAMIC" or name == "_GLOBAL_OFFSET_TABLE_" or name == "_PROCEDURE_LINKAGE_TABLE_"
}

pure absolute_pcrel_issue(unit: object.Object, section: object.Section, offset: Int, machine: request.Machine, kind_code: Int, name: Str) -> ScanIssue {
  let kind_label = relocpie.pcrel_name(machine, kind_code) ?? "PC-relative"
  ScanIssue(
    input: unit.name,
    section: section.name,
    offset: offset,
    message: f"{unit.name}:({section.name}): {kind_label} relocation at offset {placement.hex(offset)} against absolute symbol `{symnames.base(name)}' can not be used when making a position-independent output; recompile with -fPIC",
  )
}

pure preemptible_pcrel_issue(unit: object.Object, section: object.Section, offset: Int, machine: request.Machine, kind_code: Int, name: Str) -> ScanIssue {
  let kind_label = relocpie.pcrel_name(machine, kind_code) ?? "PC-relative"
  ScanIssue(
    input: unit.name,
    section: section.name,
    offset: offset,
    message: f"{unit.name}:({section.name}): {kind_label} relocation at offset {placement.hex(offset)} against preemptible symbol `{name}' can not be used; recompile with -fPIC, or make the symbol non-preemptible with -fvisibility=hidden or -Bsymbolic",
  )
}

pure scan_objects(scan: Scan, objects: List[object.Object], libraries: List[inputs.DynamicInput], object_index: Int, machine: request.Machine, kind: request.OutputKind, sites: Map[plan.Site], import_set: Map[Bool], promoted: Map[Bool], extra: Map[object.Symbol], slots: Map[Int], got_index: Int, objects_len: Int, wanted: request.Request, applied: versioning.Applied?) -> Result[Scan, failure.LinkError] {
  let unit = objects[object_index]
  let absolute = relocpie.absolute_64(machine)
  var result = scan
  var seen_fixed: Map[Bool] = {}
  let symbol_table = unit.symbols
  let symbol_count = object.symbol_count(symbol_table)
  for section_index, section in unit.sections {
    if section.kind == abi.SHT_NULL or section.size == 0 or section.flags.word_and(SHF_ALLOC) == 0 { continue }
    if section.flags.word_and(abi.SHF_EXCLUDE) != 0 { continue }
    let relocations = unit.relocations[section_index]
    let entry_kinds = relocations.kinds
    let entry_offsets = relocations.offsets
    let entry_symbols = relocations.symbols
    let entry_addends = relocations.addends
    for entry_index in range(object.relocation_count(relocations)) {
      let kind_code = entry_kinds[entry_index]
      let offset = entry_offsets[entry_index]
      let symbol_index = entry_symbols[entry_index]
      let addend = entry_addends[entry_index]
      if (kind == request.Pie or kind == request.Shared) and pcrel_reference(machine, kind_code) and symbol_index >= unit.first_global and symbol_index < symbol_count {
        let name = symbol_table.names[symbol_index]
        if let Ok(site) = sites.get(name) {
          let chosen_table = objects[site.object].symbols
          if object.symbol_absolute(chosen_table, site.symbol) {
            result.issues += [absolute_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          } else if kind == request.Shared and preemptible_at(chosen_table, site.symbol, wanted, applied, name) and !function_kind(object.symbol_kind(chosen_table, site.symbol)) {
            result.issues += [preemptible_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          }
        } else if let Ok(chosen) = extra.get(name) {
          if chosen.place is object.Absolute {
            result.issues += [absolute_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          } else if kind == request.Shared and preemptible(chosen, wanted, applied, name) and !function_kind(chosen.kind) {
            result.issues += [preemptible_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          }
        } else if !object.symbol_undefined(symbol_table, symbol_index) and !object.symbol_common(symbol_table, symbol_index) {
          if object.symbol_absolute(symbol_table, symbol_index) {
            result.issues += [absolute_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          } else if kind == request.Shared and preemptible_at(symbol_table, symbol_index, wanted, applied, name) and !function_kind(object.symbol_kind(symbol_table, symbol_index)) {
            result.issues += [preemptible_pcrel_issue(unit, section, offset, machine, kind_code, name)]
          }
        } else if !linker_defined(name) {
          let visibility = object.symbol_visibility(symbol_table, symbol_index)
          let visible = visibility != STV_HIDDEN and visibility != STV_INTERNAL
          var has_import = false
          var imported_kind = 0
          if visible {
            let binding = versioning.resolve_import(name, libraries, objects)
            if binding.library != null {
              has_import = true
              imported_kind = binding.kind
            }
          }
          if has_import {
            if kind == request.Shared and !function_kind(imported_kind) {
              let message = f"{unit.name}:({section.name}): {relocpie.pcrel_name(machine, kind_code) ?? "PC-relative"} relocation at offset {placement.hex(offset)} against symbol `{name}' can not be used; recompile with -fPIC"
              result.issues += [ScanIssue(input: unit.name, section: section.name, offset: offset, message: message)]
            }
          } else if object.symbol_bind(symbol_table, symbol_index) == abi.STB_WEAK {
            let message = f"{unit.name}:({section.name}): {relocpie.pcrel_name(machine, kind_code) ?? "PC-relative"} relocation at offset {placement.hex(offset)} against undefined symbol `{name}' can not be used when making a position-independent output; recompile with -fPIC"
            result.issues += [ScanIssue(input: unit.name, section: section.name, offset: offset, message: message)]
          }
        }
      }
      let meaning = got.reference(machine, kind_code)
      let narrow = relocpie.narrow_absolute(machine, kind_code)
      if narrow != null and relative_output(kind) {
        if !is_absolute_at(sites, objects, extra, symbol_table, symbol_index) {
          let symbol_name = symbol_table.names[symbol_index]
          let label = if symbol_name == "" { "a local symbol" } else { symbol_name }
          return Err(failure.LinkError.Usage(message: f"{unit.name}:({section.name}): {narrow} relocation at offset {placement.hex(offset)} against symbol `{label}' can not be used; recompile with -fPIC"))
        }
      }
      if kind_code == absolute {
        let writable = section.flags.word_and(SHF_WRITE) != 0
        if object.symbol_absolute(symbol_table, symbol_index) { continue }
        var textrel = false
        var name = symbol_table.names[symbol_index]
        if symbol_index < unit.first_global {
          let local = input_local_target(object_index, symbol_table, symbol_index)
          let relative = relative_output(kind)
          if relative {
            if let target_symbol = local {
              result.relative += [RelativeSpec(place_owner: object_index, place_section: section_index, place_offset: offset, target: target_symbol, addend: addend)]
              textrel = !writable
              if name == "" { name = section.name }
            }
          }
        } else {
          match decide(name, kind, sites, objects, import_set, wanted, applied, extra) {
            Relative => {
              if relative_output(kind) {
                result.relative += [RelativeSpec(place_owner: object_index, place_section: section_index, place_offset: offset, target: global_reference(name), addend: addend)]
                textrel = !writable
              }
            }
            Named => {
              if kind == request.Exec and name in promoted {
                ()
              } else {
                result.named += [NamedSpec(place_owner: object_index, place_section: section_index, place_offset: offset, kind: absolute, name: name, addend: addend)]
                result.imports = add_unique(result.imports, name)
                textrel = !writable
              }
            }
            Absent => ()
          }
        }
        if textrel {
          result.textrel = true
          if wanted.z_text { return Err(textrel_error(unit, section, offset, name)) }
        }
        continue
      }
      if relative_output(kind) and meaning is relocation.Address and symbol_index >= unit.first_global and symbol_index < symbol_count {
        let name = symbol_table.names[symbol_index]
        let width = field_width(machine, kind_code)
        let marker_only = width != null and width == 0
        var extra_defined = false
        if let Ok(known) = extra.get(name) {
          if !(known.place is object.Undefined) { extra_defined = true }
        }
        let locally_defined = name in sites or name in promoted or extra_defined
        if !marker_only and !is_absolute_at(sites, objects, extra, symbol_table, symbol_index) and !locally_defined and object.symbol_bind(symbol_table, symbol_index) != abi.STB_WEAK and !call_through_plt(machine, kind_code) and name in import_set {
          if kind == request.Shared {
            let kind_label = relocpie.pcrel_name(machine, kind_code) ?? "PC-relative"
            let message = f"{unit.name}:({section.name}): {kind_label} relocation at offset {placement.hex(offset)} against preemptible symbol `{name}' can not be used; recompile with -fPIC, or make the symbol non-preemptible with -fvisibility=hidden or -Bsymbolic"
            return Err(failure.LinkError.Overflow(input: unit.name, section: section.name, offset: offset, message: message))
          }
          return Err(failure.unsupported(f"{unit.name}:({section.name}): relocation type {kind_code} against undefined symbol {name} needs a copy relocation or -fPIC"))
        }
      }
      if meaning is relocation.TpSlot {
        if got_index < 0 { return Err(failure.malformed("<linker>", "thread-local relocation without a global offset table")) }
        let key = got.tp_key(unit, object_index, symbol_index)
        let first = slots.get(key) ?? -1
        if first < 0 { return Err(failure.malformed(unit.name, "thread-local relocation without a slot")) }
        let slot_key = f"t:{first}"
        if slot_key not in seen_fixed {
          seen_fixed[slot_key] = true
          let slot_offset = first * WORD_SIZE
          let tpoff = relocpie.tpoff(machine)
          let symbol_name = symbol_table.names[symbol_index]
          if symbol_index < unit.first_global {
            if kind == request.Shared {
              let local = input_local_target(object_index, symbol_table, symbol_index)
              if local != null {
                result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: tpoff, addend: 0, target: local)]
              }
            }
          } else {
            match decide(symbol_name, kind, sites, objects, import_set, wanted, applied, extra) {
              Named => {
                result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: tpoff, name: symbol_name, addend: 0)]
                result.imports = add_unique(result.imports, symbol_name)
              }
              Relative => {
                if kind == request.Shared {
                  if object.symbol_absolute(symbol_table, symbol_index) {
                    result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: tpoff, addend: symbol_table.values[symbol_index], target: null)]
                  } else if symbol_name in sites {
                    result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: tpoff, addend: 0, target: global_reference(symbol_name))]
                  } else {
                    let local = input_local_target(object_index, symbol_table, symbol_index)
                    if local != null {
                      result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: tpoff, addend: 0, target: local)]
                    }
                  }
                }
              }
              Absent => ()
            }
          }
        }
      }
      if meaning is relocation.Descriptor {
        if got_index < 0 { return Err(failure.malformed("<linker>", "thread-local relocation without a global offset table")) }
        let key = got.descriptor_key(unit, object_index, symbol_index)
        let first = slots.get(key) ?? -1
        if first < 0 { return Err(failure.malformed(unit.name, "thread-local relocation without a slot")) }
        let slot_key = f"d:{first}"
        if slot_key not in seen_fixed {
          seen_fixed[slot_key] = true
          let slot_offset = first * WORD_SIZE
          let symbol_name = symbol_table.names[symbol_index]
          var named = false
          if symbol_index >= unit.first_global {
            match decide(symbol_name, kind, sites, objects, import_set, wanted, applied, extra) {
              Named => {
                result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: relocpie.tlsdesc(machine), name: symbol_name, addend: 0)]
                result.imports = add_unique(result.imports, symbol_name)
                named = true
              }
              else => ()
            }
          }
          if !named {
            var target: object.Symbol? = null
            if symbol_index < unit.first_global {
              target = input_local_target(object_index, symbol_table, symbol_index)
            } else if symbol_name in sites or symbol_name in extra {
              target = global_reference(symbol_name)
            } else if object.symbol_absolute(symbol_table, symbol_index) {
              target = null
            }
            let constant = if target == null and symbol_index < unit.first_global { symbol_table.values[symbol_index] + addend } else if target == null { addend } else { 0 }
            result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: relocpie.tlsdesc(machine), addend: constant, target: target)]
          }
        }
      }
      if meaning is relocation.ModuleSlot {
        if got.relaxes_tlsld(machine, kind, wanted.relax) { continue }
        if got_index < 0 { return Err(failure.malformed("<linker>", "thread-local relocation without a global offset table")) }
        let key = got.module_key(unit, object_index, symbol_index)
        let first = slots.get(key) ?? -1
        if first < 0 { return Err(failure.malformed(unit.name, "thread-local relocation without a slot")) }
        let slot_key = f"m:{first}"
        if slot_key not in seen_fixed {
          seen_fixed[slot_key] = true
          let slot_offset = first * WORD_SIZE
          result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: relocpie.dtpmod(machine), addend: 0)]
        }
      }
      if meaning is relocation.TlsGd {
        if got_index < 0 { return Err(failure.malformed("<linker>", "thread-local relocation without a global offset table")) }
        let key = got.tlsgd_key(unit, object_index, symbol_index)
        let first = slots.get(key) ?? -1
        if first < 0 { return Err(failure.malformed(unit.name, "thread-local relocation without a slot")) }
        let slot_key = f"gd:{first}"
        if slot_key not in seen_fixed {
          seen_fixed[slot_key] = true
          let slot_offset = first * WORD_SIZE
          let symbol_name = symbol_table.names[symbol_index]
          var named = false
          if symbol_index >= unit.first_global {
            match decide(symbol_name, kind, sites, objects, import_set, wanted, applied, extra) {
              Named => {
                result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: relocpie.dtpmod(machine), name: symbol_name, addend: 0)]
                result.named += [NamedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset + WORD_SIZE, kind: relocpie.tls_offset(machine), name: symbol_name, addend: 0)]
                result.imports = add_unique(result.imports, symbol_name)
                named = true
              }
              else => ()
            }
          }
          if !named {
            result.fixed += [FixedSpec(place_owner: objects_len, place_section: got_index, place_offset: slot_offset, kind: relocpie.dtpmod(machine), addend: 0, target: null)]
          }
        }
      }
    }
  }
  Ok(result)
}

pure build_relocations(machine: request.Machine, relative: List[RelativeSpec], named: List[NamedSpec], fixed: List[FixedSpec], objects_len: Int, dynindex: Map[Int]) -> Result[linker.Part, failure.LinkError] {
  let count = relative.len() + named.len() + fixed.len()
  if count == 0 { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let absolute = relocpie.absolute_64(machine)
  let relative_kind = relocpie.relative(machine)
  var data_parts: List[Bytes] = []
  var symbols: List[object.Symbol] = []
  var known: Map[Int] = {}
  var fills: List[object.Relocation] = []
  var index = 0
  for spec in relative {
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
  for spec in named {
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
  for spec in fixed {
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

type PlacedRelative = {index: Int, chunk: Int, offset: Int, packable: Bool}
type RelrGroup = {chunk: Int, words: List[Int]}
type RelrPlan = {groups: List[RelrGroup], removed: Map[Bool]}
type Spot = {chunk: Int, offset: Int}
type KeptRelative = {index: Int, chunk: Int, offset: Int}

pure append_sections(base: object.Object, parts: List[linker.Part]) -> object.Object {
  var sections = base.sections
  var relocations = base.relocations
  for part in parts {
    sections += part.sections
    for entries in part.relocations { relocations += [object.columns_of_relocations(entries)] }
  }
  object.Object(name: base.name, machine: base.machine, sections: sections, symbols: base.symbols, first_global: base.first_global, relocations: relocations)
}

pure simulate_layout(objects: List[object.Object], base: object.Object, parts: List[linker.Part], sites: Map[plan.Site], slots: Map[Int], imports: Map[Bool], machine: request.Machine, wanted: request.Request, kind: request.OutputKind, bind_now: Bool) -> Result[plan.Layout, failure.LinkError] {
  let tentative = append_sections(base, parts)
  let resolution = plan.Resolution(objects: objects + [tentative], sites: sites, slots: slots, imports: imports, output_kind: kind, allow_undefined: true)
  let options = segs.for_request(wanted, segs.needs_executable_stack(objects))
  arrange.arrange(resolution, machine, wanted.limits, kind, bind_now, options, placement.settings_of(wanted))
}

pure spots_of(layout: plan.Layout) -> Map[Spot] {
  var found: Map[Spot] = {}
  for chunk_index, chunk in layout.chunks {
    for piece in chunk.pieces {
      found[f"{piece.object}:{piece.section}"] = Spot(chunk: chunk_index, offset: piece.offset)
    }
  }
  found
}

pure place_relatives(layout: plan.Layout, specs: List[RelativeSpec], objects: List[object.Object], base: object.Object, objects_len: Int, section_starts: Map[Int]) -> Result[List[PlacedRelative], failure.LinkError] {
  let spots = spots_of(layout)
  var out: List[PlacedRelative] = []
  for index, spec in specs {
    let key = f"{spec.place_owner}:{spec.place_section}"
    if key not in spots { return Err(failure.malformed("<linker>", "a dynamic relocation's place is not in the output")) }
    let spot = spots.get(key) ?? Spot(chunk: 0, offset: 0)
    let chunk = layout.chunks[spot.chunk]
    let offset = spot.offset + spec.place_offset
    let start = section_starts.get(chunk.name) ?? null
    let aligned_start = start == null or (start ?? 0) % WORD_SIZE == 0
    let align = if spec.place_owner < objects_len { objects[spec.place_owner].sections[spec.place_section].align } else { base.sections[spec.place_section].align }
    let packable = chunk.flags.word_and(SHF_EXECINSTR) == 0 and aligned_start and align % WORD_SIZE == 0 and offset >= 0 and offset % WORD_SIZE == 0
    out += [PlacedRelative(index: index, chunk: spot.chunk, offset: offset, packable: packable)]
  }
  Ok(out)
}

pure plan_relr(places: List[PlacedRelative], chunks_len: Int) -> Result[RelrPlan, failure.LinkError] {
  var groups: List[RelrGroup] = []
  var removed: Map[Bool] = {}
  for chunk_index in range(chunks_len) {
    var members: List[PlacedRelative] = []
    for place in places {
      if place.packable and place.chunk == chunk_index { members += [place] }
    }
    if members.is_empty() { continue }
    let ordered = members |> sort-by .offset
    let offsets = [item.offset for item in ordered]
    let encoded = packed.relr(offsets)?
    if !encoded.unpacked.is_empty() { return Err(failure.malformed("<linker>", "a relative relocation that RELR cannot encode")) }
    var words: List[Int] = []
    let count = encoded.data.len() / WORD_SIZE
    for index in range(count) { words += [bytes.read_le(encoded.data, 8, index * WORD_SIZE) ?? 0] }
    groups += [RelrGroup(chunk: chunk_index, words: words)]
    for item in ordered { removed[f"{item.index}"] = true }
  }
  Ok(RelrPlan(groups: groups, removed: removed))
}

pure kept_indices(places: List[PlacedRelative], removed: Map[Bool]) -> List[Int] {
  var kept: List[KeptRelative] = []
  for place in places {
    if f"{place.index}" in removed { continue }
    kept += [KeptRelative(index: place.index, chunk: place.chunk, offset: place.offset)]
  }
  let sorted = kept |> sort-by .offset |> sort-by .chunk
  [item.index for item in sorted]
}

pure relr_part(groups: List[RelrGroup], layout: plan.Layout, machine: request.Machine, android_tags: Bool) -> Result[linker.Part, failure.LinkError] {
  let absolute = relocpie.absolute_64(machine)
  var data_parts: List[Bytes] = []
  var symbols: List[object.Symbol] = []
  var fills: List[object.Relocation] = []
  var at = 0
  for group in groups {
    let chunk = layout.chunks[group.chunk]
    if chunk.pieces.is_empty() { return Err(failure.malformed("<linker>", "packed relative relocations without an output section piece")) }
    let anchor = chunk.pieces[0]
    let symbol_index = symbols.len()
    symbols += [object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.InObject(anchor.object, anchor.section))]
    for word in group.words {
      if word.word_and(1) == 0 {
        data_parts += [pack.word(0)]
        fills += [object.Relocation(offset: at, kind: absolute, symbol: symbol_index, addend: word - anchor.offset)]
      } else {
        data_parts += [pack.word(word)]
      }
      at += WORD_SIZE
    }
  }
  let data = bytes.concat(data_parts)
  let kind = if android_tags { SHT_ANDROID_RELR } else { SHT_RELR }
  Ok(linker.Part(
    sections: [object.Section(name: ".relr.dyn", kind: kind, flags: SHF_ALLOC, align: WORD_SIZE, entry_size: WORD_SIZE, size: data.len(), link: 0, info: 0, data: data)],
    symbols: symbols,
    relocations: [fills],
  ))
}

pure section_place(layout: plan.Layout, owner: Int, section: Int, offset: Int) -> Result[Int, failure.LinkError] {
  if owner < 0 or owner >= layout.addresses.len() { return Err(failure.malformed("<linker>", "a dynamic relocation's place is outside the output")) }
  let row = layout.addresses[owner]
  if section < 0 or section >= row.len() { return Err(failure.malformed("<linker>", "a dynamic relocation's place is outside the output")) }
  let base = row[section]
  if base == null { return Err(failure.malformed("<linker>", "a dynamic relocation's place is not loaded")) }
  Ok((base ?? 0) + offset)
}

pure target_address_at(table: object.SymbolColumns, index: Int, owner: Int, layout: plan.Layout, objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], objects_len: Int) -> Result[Int, failure.LinkError] {
  let value = table.values[index]
  let tag = object.symbol_place_tag(table, index)
  if tag == object.PLACE_IN_SECTION {
    let section = table.sections[index]
    let base = section_place(layout, owner, section, 0)?
    return Ok(base + value)
  }
  if tag == object.PLACE_IN_OBJECT {
    let sec_owner = table.sections[index]
    let subsections = table.subsections
    let section = if subsections != null { subsections[index] } else { -1 }
    return arrange.place_address(layout, object.InObject(sec_owner, section), value)
  }
  if tag == object.PLACE_ABSOLUTE { return Ok(value) }
  if tag == object.PLACE_UNDEFINED {
    let name = table.names[index]
    if name != "" {
      if let Ok(site) = sites.get(name) {
        return target_address_at(objects[site.object].symbols, site.symbol, site.object, layout, objects, sites, extra, objects_len)
      }
      if let Ok(known) = extra.get(name) {
        return target_address(known, objects_len, layout, objects, sites, extra, objects_len)
      }
    }
    return Ok(0)
  }
  arrange.place_address(layout, object.symbol_place(table, index), value)
}

pure target_address(symbol: object.Symbol, owner: Int, layout: plan.Layout, objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], objects_len: Int) -> Result[Int, failure.LinkError] {
  match symbol.place {
    object.InSection(section) => {
      let base = section_place(layout, owner, section, 0)?
      Ok(base + symbol.value)
    }
    object.InObject(_, _) => arrange.place_address(layout, symbol.place, symbol.value)
    object.Absolute => Ok(symbol.value)
    object.Undefined => {
      if symbol.name != "" {
        if let Ok(site) = sites.get(symbol.name) {
          return target_address_at(objects[site.object].symbols, site.symbol, site.object, layout, objects, sites, extra, objects_len)
        }
        if let Ok(known) = extra.get(symbol.name) {
          return target_address(known, objects_len, layout, objects, sites, extra, objects_len)
        }
      }
      Ok(0)
    }
    else => arrange.place_address(layout, symbol.place, symbol.value)
  }
}

pure packed_fixed_addend(spec: FixedSpec, layout: plan.Layout, objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], objects_len: Int) -> Result[Int, failure.LinkError] {
  if spec.target == null { return Ok(spec.addend) }
  let target = spec.target ?? global_reference("")
  let address = target_address(target, objects_len, layout, objects, sites, extra, objects_len)?
  let template = thread.segment(layout)
  if template == null { return Err(failure.unsupported("thread-local relocation in an output without thread-local data")) }
  Ok(address - thread.block_start(template) + spec.addend)
}

pure android_relocs(machine: request.Machine, relative: List[RelativeSpec], named: List[NamedSpec], fixed: List[FixedSpec], layout: plan.Layout, objects: List[object.Object], sites: Map[plan.Site], extra: Map[object.Symbol], dynindex: Map[Int], objects_len: Int) -> Result[List[packed.Rela], failure.LinkError] {
  var out: List[packed.Rela] = []
  let relative_kind = relocpie.relative(machine)
  for spec in relative {
    let place = section_place(layout, spec.place_owner, spec.place_section, spec.place_offset)?
    let target = target_address(spec.target, objects_len, layout, objects, sites, extra, objects_len)?
    out += [packed.Rela(offset: place, sym: 0, kind: relative_kind, addend: target + spec.addend)]
  }
  for spec in named {
    let place = section_place(layout, spec.place_owner, spec.place_section, spec.place_offset)?
    let symbol_index = dynindex.get(spec.name) ?? -1
    if symbol_index < 0 { return Err(failure.malformed("<linker>", f"dynamic relocation against {spec.name}, which is not in .dynsym")) }
    out += [packed.Rela(offset: place, sym: symbol_index, kind: spec.kind, addend: spec.addend)]
  }
  for spec in fixed {
    let place = section_place(layout, spec.place_owner, spec.place_section, spec.place_offset)?
    let addend = packed_fixed_addend(spec, layout, objects, sites, extra, objects_len)?
    out += [packed.Rela(offset: place, sym: 0, kind: spec.kind, addend: addend)]
  }
  Ok(out)
}

pure build_plt(names: List[Str], machine: request.Machine, bti: Bool, pac: Bool, weak: Map[Bool] = {}) -> linker.Part {
  let stride = pltcode.entry_size(machine, bti, pac)
  let size = pltcode.HEADER_SIZE + names.len() * stride
  var symbols: List[object.Symbol] = []
  for index, name in names {
    let bind = if name in weak { abi.STB_WEAK } else { abi.STB_GLOBAL }
    symbols += [object.Symbol(name: f"{symnames.base(name)}$plt", value: pltcode.entry_offset(index, stride), size: 0, bind: abi.STB_LOCAL, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
    symbols += [object.Symbol(name: name, value: pltcode.entry_offset(index, stride), size: 0, bind: bind, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
  }
  linker.Part(
    sections: [object.Section(name: ".plt", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC + SHF_EXECINSTR, align: 16, entry_size: stride, size: size, link: 0, info: 0, data: bytes.concat([pack.padding(size)?]))],
    symbols: symbols,
    relocations: [[]],
  )
}

pure build_got_plt(machine: request.Machine, count: Int) -> Result[linker.Part, failure.LinkError] {
  if count == 0 and machine != request.Amd64 { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let size = PLT_HEADER_SIZE + count * WORD_SIZE
  Ok(linker.Part(
    sections: [object.Section(name: ".got.plt", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC + SHF_WRITE, align: 8, entry_size: 0, size: size, link: 0, info: 0, data: bytes.concat([pack.padding(size)?]))],
    symbols: [],
    relocations: [[]],
  ))
}

pure build_rela_plt(machine: request.Machine, names: List[Str], dynindex: Map[Int]) -> Result[linker.Part, failure.LinkError] {
  if names.is_empty() { return Ok(linker.Part(sections: [], symbols: [], relocations: [])) }
  let jump = relocpie.jump_slot(machine)
  let zero = pack.padding(8)?
  var data_parts: List[Bytes] = []
  for name in names {
    let symbol_index = dynindex.get(name) ?? -1
    if symbol_index < 0 { return Err(failure.malformed("<linker>", f"procedure linkage table entry for {name}, which is not in .dynsym")) }
    let number = symbol_index * HIGH32 + jump
    data_parts += [zero, pack.field(number, 8)?, zero]
  }
  let data = bytes.concat(data_parts)
  Ok(linker.Part(
    sections: [object.Section(name: ".rela.plt", kind: abi.SHT_RELA, flags: SHF_ALLOC, align: 8, entry_size: RELA_SIZE, size: data.len(), link: 0, info: 0, data: data)],
    symbols: [],
    relocations: [[]],
  ))
}

# Whether a symbol name is one of the linker-defined section boundaries that -z start-stop-visibility=protected exports.
pure boundary_name(name: Str) -> Bool {
  name.starts_with("__start_") or name.starts_with("__stop_")
}

## The .interp section that names the program interpreter at path.
export pure interpreter(path: Str) -> linker.Part {
  let data = bytes.concat([elfn.encode(path), b"\0"])
  linker.Part(
    sections: [object.Section(name: ".interp", kind: abi.SHT_PROGBITS, flags: SHF_ALLOC, align: 1, entry_size: 0, size: data.len(), link: 0, info: 0, data: data)],
    symbols: [], relocations: [[]],
  )
}

## The parts to add after the base linker object for a dynamic PIE, shared library or exporting executable.
## objects.len() is the final linker object's index, and the base object's section indices stay the same in the joined
## object. extra holds the linker's own definitions that can become dynamic symbols: --defsym aliases, PROVIDE symbols,
## common storage and the boundary symbols. live names the globals that survived --gc-sections, if it ran.
export pure parts(objects: List[object.Object], base: object.Object, sites: Map[plan.Site], machine: request.Machine, wanted: request.Request, libraries: List[inputs.DynamicInput], slots: Map[Int], applied: versioning.Applied? = null, extra: List[object.Symbol] = [], plt_bti: Bool = false, plt_pac: Bool = false, live: Map[Bool]? = null, prebuilt: versioning.ImportIndex? = null) -> Result[List[linker.Part], failure.LinkError] {
  let kind = wanted.output_kind
  let objects_len = objects.len()
  let import_set = external_names(objects, libraries, kind, promotes_weak(wanted, kind), live)
  let got_index = got_section(base)
  var extra_map: Map[object.Symbol] = {}
  for symbol in extra { extra_map[symbol.name] = symbol }
  let import_index = prebuilt ?? versioning.import_index(libraries, objects)
  var plan = plan_imports(objects, sites, extra_map, import_set, libraries, import_index, machine, wanted)?
  let cie = cie_imports(base.sections, base.symbols, base.relocations, objects, sites, extra_map, import_set, libraries, kind)?
  if !cie.keys.is_empty() or !cie.promoted.is_empty() {
    var promoted = plan.promoted
    for name in cie.promoted { promoted[name] = true }
    var canonical = plan.canonical
    for name in cie.keys { if name not in canonical { canonical += [name] } }
    var planned = plan.exports
    var known_exports: Map[Bool] = {}
    for item in planned { known_exports[item.name] = true }
    for item in cie.exports {
      if item.name in known_exports { continue }
      known_exports[item.name] = true
      planned += [item]
    }
    plan = {...plan, promoted: promoted, canonical: canonical, exports: planned}
  }
  var exports = exports_of(objects, sites, wanted, applied, kind)
  var seen: Map[Bool] = {}
  for item in exports { seen[item.name] = true }
  if kind == request.Exec or kind == request.Pie {
    for entry in plan.exports {
      if entry.name in seen { continue }
      seen[entry.name] = true
      exports += [entry]
    }
  }
  for symbol in extra {
    if !bindable(symbol) or symbol.place is object.Undefined or symbol.place is object.Common { continue }
    var take = kind == request.Shared or wanted.export_dynamic
    if wanted.dynamic_list_data and !is_function(symbol) { take = true }
    if wanted.z_start_stop_visibility_protected and boundary_name(symbol.name) { take = true }
    if let settings = applied {
      if settings.listed.get(symbol.name) ?? false { take = true }
      if settings.localized.get(symbol.name) ?? false { take = false }
    }
    if !take { continue }
    if symbol.name in seen { continue }
    seen[symbol.name] = true
    exports += [Export(name: symbol.name, symbol: symbol)]
  }
  var names: List[Str] = []
  var seen_names: Map[Bool] = {}
  for raw in plt_names(objects, sites, extra_map, import_set, machine, kind, wanted, applied) + cie.plt_entries {
    let name = plan.alias_of.get(raw) ?? raw
    if name not in seen_names {
      seen_names[name] = true
      names += [name]
    }
  }
  for name in plan.canonical {
    if name not in seen_names {
      seen_names[name] = true
      names += [name]
    }
  }
  var scan = scan_got(Scan(relative: [], named: [], fixed: [], imports: []), base, got_index, machine, kind, sites, objects, import_set, plan.promoted, extra_map, objects_len, wanted, applied)
  var object_index = 0
  while object_index < objects_len {
    scan = scan_objects(scan, objects, libraries, object_index, machine, kind, sites, import_set, plan.promoted, extra_map, slots, got_index, objects_len, wanted, applied)?
    object_index += 1
  }
  if !scan.issues.is_empty() {
    if scan.issues.len() == 1 {
      let issue = scan.issues[0]
      return Err(failure.LinkError.Overflow(input: issue.input, section: issue.section, offset: issue.offset, message: issue.message))
    }
    return Err(failure.LinkError.Report(lines: [issue.message for issue in scan.issues]))
  }
  var exported_names: Map[Bool] = {}
  for entry in exports { exported_names[entry.name] = true }
  var imports: List[Str] = []
  var seen_imports: Map[Bool] = {}
  for name in names + scan.imports {
    if name not in sites and name not in extra_map and name not in exported_names and name not in seen_imports {
      seen_imports[name] = true
      imports += [name]
    }
  }
  let needed = sonames(libraries)
  let audit_value = wanted.audit.join(":")
  var depaudit_parts = wanted.depaudit
  for input in libraries {
    if input.library.audit != "" { depaudit_parts += [input.library.audit] }
  }
  let depaudit_value = depaudit_parts.join(":")
  let runpath_string = wanted.rpaths.join(":")
  let soname_value = wanted.soname ?? ""
  var tail_strings: List[Str] = []
  for name in needed { tail_strings += [name] }
  for value in wanted.auxiliaries { if value != "" { tail_strings += [value] } }
  for value in wanted.filters { if value != "" { tail_strings += [value] } }
  if audit_value != "" { tail_strings += [audit_value] }
  if depaudit_value != "" { tail_strings += [depaudit_value] }
  if !wanted.rpaths.is_empty() { tail_strings += [runpath_string] }
  if soname_value != "" { tail_strings += [soname_value] }
  let tables = build_tables(objects, machine, wanted, libraries, import_index, sites, imports, exports, tail_strings, applied)?
  let dynindex = tables.dynindex
  let dynstr = tables.dynstr
  var extras: List[linker.Part] = []
  var next_section = base.sections.len()
  let linker_path = wanted.dynamic_linker ?? ""
  if linker_path != "" {
    extras += [interpreter(linker_path)]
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
  if !plan.relro_symbols.is_empty() {
    let copy_part = linker.Part(
      sections: [object.Section(name: ".copyrel.rel.ro", kind: abi.SHT_NOBITS, flags: SHF_ALLOC + SHF_WRITE, align: plan.relro_align, entry_size: 0, size: plan.relro_size, link: 0, info: 0, data: b"")],
      symbols: plan.relro_symbols,
      relocations: [[]],
    )
    let relro_section = next_section
    extras += [copy_part]
    next_section += 1
    for copy in plan.relro_copies {
      scan.named += [NamedSpec(place_owner: objects_len, place_section: relro_section, place_offset: copy.offset, kind: relocpie.copy(machine), name: copy.name, addend: 0)]
    }
  }
  let plt_stride = pltcode.entry_size(machine, plt_bti, plt_pac)
  var self_plt: Map[Bool] = {}
  if kind == request.Shared {
    for name in names {
      if let Ok(site) = sites.get(name) {
        let target_table = objects[site.object].symbols
        if object.symbol_visibility(target_table, site.symbol) != STV_PROTECTED and preemptible_at(target_table, site.symbol, wanted, applied, name) { self_plt[name] = true }
      }
    }
  }
  let plt_part = build_plt(names, machine, plt_bti, plt_pac, self_plt)
  var plt_aliases: List[object.Symbol] = []
  var name_at: Map[Int] = {}
  for index, name in names { name_at[name] = index }
  if kind == request.Exec or kind == request.Pie {
    for alias in plan.aliases {
      let key = plan.alias_of.get(alias) ?? ""
      if let Ok(index) = name_at.get(key) {
        plt_aliases += [object.Symbol(name: alias, value: pltcode.entry_offset(index, plt_stride), size: 0, bind: abi.STB_GLOBAL, kind: STT_FUNC, visibility: 0, place: object.InSection(0))]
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
    let rela_plt = build_rela_plt(machine, names, dynindex)?
    extras += [rela_plt]
    next_section += 1
  }
  let packing = wanted.pack_dyn_relocs
  let use_relr = packing == request.PackRelr or packing == request.PackAndroidRelr
  let use_android = packing == request.PackAndroid or packing == request.PackAndroidRelr
  var kept_relative: List[RelativeSpec] = scan.relative
  var relr_parts: List[linker.Part] = []
  let bind_now = wanted.z_now ?? false
  if use_relr or use_android {
    let baseline = simulate_layout(objects, base, extras, sites, slots, import_set, machine, wanted, kind, bind_now)?
    let places = place_relatives(baseline, scan.relative, objects, base, objects_len, wanted.section_start)?
    var removed: Map[Bool] = {}
    if use_relr {
      let planned = plan_relr(places, baseline.chunks.len())?
      removed = planned.removed
      let built = relr_part(planned.groups, baseline, machine, wanted.use_android_relr_tags)?
      relr_parts += [built]
    }
    let kept = kept_indices(places, removed)
    kept_relative = [scan.relative[index] for index in kept]
  }
  let rela_count = kept_relative.len() + scan.named.len() + scan.fixed.len()
  let needed_offsets = [strtab.offset(dynstr, name) for name in needed]
  let soname_offset = if soname_value != "" { strtab.offset(dynstr, soname_value) } else { null }
  let runpath_tag = if wanted.rpaths.is_empty() { null } else if wanted.enable_new_dtags { 29 } else { 15 }
  let runpath_offset = if wanted.rpaths.is_empty() { null } else { strtab.offset(dynstr, runpath_string) }
  let init_name = wanted.init ?? "_init"
  let fini_name = wanted.fini ?? "_fini"
  let facts = dynsec.LinkFacts(
    needed: needed_offsets,
    soname: soname_offset,
    runpath_tag: runpath_tag,
    runpath: runpath_offset,
    auxiliary: [strtab.offset(dynstr, value) for value in wanted.auxiliaries],
    filter: [strtab.offset(dynstr, value) for value in wanted.filters],
    audit: if audit_value == "" { null } else { strtab.offset(dynstr, audit_value) },
    depaudit: if depaudit_value == "" { null } else { strtab.offset(dynstr, depaudit_value) },
    rela_count: rela_count,
    relative_count: kept_relative.len(),
    plt_count: names.len(),
    hash: wanted.hash_style == null or wanted.hash_style == request.HashBoth or wanted.hash_style == request.HashSysv,
    gnu_hash: wanted.hash_style == null or wanted.hash_style == request.HashBoth or wanted.hash_style == request.HashGnu,
    got_plt: !names.is_empty(),
    init: init_name in sites,
    fini: fini_name in sites,
    init_name: init_name,
    fini_name: fini_name,
    now: wanted.z_now ?? false,
    origin: wanted.z_origin,
    global: wanted.z_global,
    initfirst: wanted.z_initfirst,
    interpose: wanted.z_interpose,
    nodefaultlib: wanted.z_nodefaultlib,
    nodump: !wanted.z_dump,
    pie: kind == request.Pie,
    debug: kind != request.Shared and !wanted.z_rodynamic,
    spare: wanted.spare_dynamic_tags,
    versym: tables.versym,
    verneed: tables.verneed_count,
    verdef: tables.verdef_count,
    bti: plt_bti,
    pac: plt_pac,
    textrel: scan.textrel,
    android_relocs: use_android,
    relr: use_relr,
    android_relr_tags: wanted.use_android_relr_tags,
    arrays: dynsec.array_sections(objects),
    static_tls: has_tp_slot(slots),
    no_open: !wanted.z_dlopen,
    variant_pcs: plt_variant_pcs(machine, names, sites, objects, import_index, extra_map),
  )
  let dynamic = dynsec.part(dynsec.link_entries(facts), machine, "_DYNAMIC" in sites, writable: !wanted.z_rodynamic)?
  if !use_android {
    for part in relr_parts { extras += [part] }
    if rela_count > 0 {
      let rela_dyn = build_relocations(machine, kept_relative, scan.named, scan.fixed, objects_len, dynindex)?
      extras += [rela_dyn]
      next_section += 1
    }
    extras += [dynamic]
    return Ok(extras)
  }
  var base_parts = extras
  for part in relr_parts { base_parts += [part] }
  var current_size = 0
  var keep_android_size = false
  var final_data = b""
  var iteration = 0
  while true {
    iteration += 1
    if iteration > 64 { return Err(failure.LinkError.Limit(limit: "relocations", message: "packed relocations did not converge")) }
    let placeholder = linker.Part(
      sections: [object.Section(name: ".rela.dyn", kind: SHT_ANDROID_RELA, flags: SHF_ALLOC, align: 1, entry_size: 0, size: current_size, link: 0, info: 0, data: b"")],
      symbols: [], relocations: [[]],
    )
    let trial_parts = base_parts + [placeholder, dynamic]
    let layout = simulate_layout(objects, base, trial_parts, sites, slots, import_set, machine, wanted, kind, bind_now)?
    let relocs = android_relocs(machine, kept_relative, scan.named, scan.fixed, layout, objects, sites, extra_map, dynindex, objects_len)?
    let encoded = packed.android(relocs)?
    if current_size != 0 and current_size < encoded.len() { keep_android_size = true }
    var sized = encoded
    if keep_android_size and encoded.len() < current_size {
      let padding = pack.padding(current_size - encoded.len())?
      sized = bytes.concat([encoded, padding])
    }
    if sized.len() == current_size {
      final_data = sized
      break
    }
    current_size = sized.len()
  }
  let rela_dyn = linker.Part(
    sections: [object.Section(name: ".rela.dyn", kind: SHT_ANDROID_RELA, flags: SHF_ALLOC, align: 1, entry_size: 0, size: final_data.len(), link: 0, info: 0, data: final_data)],
    symbols: [], relocations: [[]],
  )
  for part in relr_parts { extras += [part] }
  extras += [rela_dyn, dynamic]
  Ok(extras)
}
