##! The dynamic section, built from a list of typed entries. A value that is an address or a size is a relocation of
##! the linker's object, so the normal relocation pass fills it once the layout is known.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.request
use src.layout.initfini
use src.emit.pack
use src.linker.relative
use src.reloc.pie

const ENTRY_SIZE = 16
const WORD_SIZE = 8
## The symbol at the start of the table.
export const TABLE_SYMBOL = "_DYNAMIC"
const STV_HIDDEN = 2

const DT_NULL = 0
const DT_NEEDED = 1
const DT_PLTRELSZ = 2
const DT_PLTGOT = 3
const DT_HASH = 4
const DT_STRTAB = 5
const DT_SYMTAB = 6
const DT_RELA = 7
const DT_RELASZ = 8
const DT_RELAENT = 9
const DT_STRSZ = 10
const DT_SYMENT = 11
const DT_INIT = 12
const DT_FINI = 13
const DT_SONAME = 14
const DT_RPATH = 15
const DT_PLTREL = 20
const DT_DEBUG = 21
const DT_TEXTREL = 22
const DT_JMPREL = 23
const DT_INIT_ARRAY = 25
const DT_FINI_ARRAY = 26
const DT_INIT_ARRAYSZ = 27
const DT_FINI_ARRAYSZ = 28
const DT_RUNPATH = 29
const DT_FLAGS = 30
const DT_PREINIT_ARRAY = 32
const DT_PREINIT_ARRAYSZ = 33
const DT_VERSYM = 1879048176
const DT_RELACOUNT = 1879048185
const DT_RELRSZ = 35
const DT_RELR = 36
const DT_RELRENT = 37
const DT_ANDROID_RELA = 1610612753
const DT_ANDROID_RELASZ = 1610612754
const DT_ANDROID_RELR = 1879040000
const DT_ANDROID_RELRSZ = 1879040001
const DT_ANDROID_RELRENT = 1879040003
const DT_VERDEF = 1879048188
const DT_VERDEFNUM = 1879048189
const DT_VERNEED = 1879048190
const DT_VERNEEDNUM = 1879048191
const DT_FLAGS_1 = 1879048187
const DT_AARCH64_VARIANT_PCS = 1879048197
const DT_GNU_HASH = 1879047925
const DT_AARCH64_BTI_PLT = 1879048193
const DT_AARCH64_PAC_PLT = 1879048195
const DT_DEPAUDIT = 1879047931
const DT_AUDIT = 1879047932
const DT_AUXILIARY = 2147483645
const DT_FILTER = 2147483647
const DF_ORIGIN = 1
const DF_BIND_NOW = 8
const DF_TEXTREL = 4
const DF_STATIC_TLS = 16
const DF_1_NOW = 1
const DF_1_GLOBAL = 2
const DF_1_INITFIRST = 32
const DF_1_NOOPEN = 64
const DF_1_ORIGIN = 128
const DF_1_INTERPOSE = 1024
const DF_1_NODEFLIB = 2048
const DF_1_NODUMP = 4096
const DF_1_PIE = 134217728
const RELA_SIZE = 24

## The name of the output section that holds the table.
export const SECTION = ".dynamic"

## What an entry's value is. Address and Size name an output section. Defined names a symbol some input defines.
export enum Value { Constant(Int), Address(Str), Size(Str), Defined(Str) }

## One tag and its value.
export type Entry = {tag: Int, value: Value}

## What the entries of a static PIE depend on. relocations is the number of dynamic relocations, which are all relative,
## arrays names the array sections the output has, init and fini say whether an input defines init_name and fini_name,
## which `--init` and `--fini` choose and default to `_init` and `_fini`.
export type Facts = {relocations: Int, arrays: Map[Bool], init: Bool, fini: Bool, now: Bool, spare: Int, init_name: Str = "_init", fini_name: Str = "_fini"}

## The array sections that some loaded input has, by output name.
export pure array_sections(objects: List[object.Object]) -> Map[Bool] {
  var found: Map[Bool] = {}
  for unit in objects {
    for section in unit.sections {
      if section.kind == abi.SHT_NULL or section.flags.word_and(abi.SHF_ALLOC) == 0 { continue }
      let array = initfini.output_name(section.name, section.kind)
      if array != null { found[array] = true }
    }
  }
  found
}

pure array_entries(arrays: Map[Bool], name: Str, start: Int, size: Int) -> List[Entry] {
  if name not in arrays { return [] }
  [Entry(tag: start, value: Address(name)), Entry(tag: size, value: Size(name))]
}

## The entries of a static PIE, ending with the null entry and the spare ones.
export pure static_pie_entries(facts: Facts) -> List[Entry] {
  var entries: List[Entry] = []
  if facts.relocations > 0 {
    entries += [
      Entry(tag: DT_RELA, value: Address(".rela.dyn")),
      Entry(tag: DT_RELASZ, value: Constant(facts.relocations * relative.ENTRY_SIZE)),
      Entry(tag: DT_RELAENT, value: Constant(relative.ENTRY_SIZE)),
      Entry(tag: DT_RELACOUNT, value: Constant(facts.relocations)),
    ]
  }
  entries += array_entries(facts.arrays, ".init_array", DT_INIT_ARRAY, DT_INIT_ARRAYSZ)
  entries += array_entries(facts.arrays, ".preinit_array", DT_PREINIT_ARRAY, DT_PREINIT_ARRAYSZ)
  entries += array_entries(facts.arrays, ".fini_array", DT_FINI_ARRAY, DT_FINI_ARRAYSZ)
  if facts.init { entries += [Entry(tag: DT_INIT, value: Defined(facts.init_name))] }
  if facts.fini { entries += [Entry(tag: DT_FINI, value: Defined(facts.fini_name))] }
  if facts.now { entries += [Entry(tag: DT_FLAGS, value: Constant(DF_BIND_NOW))] }
  entries += [Entry(tag: DT_FLAGS_1, value: Constant(DF_1_PIE + (if facts.now { DF_1_NOW } else { 0 })))]
  entries += [Entry(tag: DT_DEBUG, value: Constant(0))]
  for _ in range(1 + facts.spare) { entries += [Entry(tag: DT_NULL, value: Constant(0))] }
  entries
}

## What the entries of a linked dynamic output depend on. needed, soname and rpath are offsets in .dynstr; the counts
## say which tables the output has; pie sets DF_1_PIE and debug adds DT_DEBUG for a debugger.
export type LinkFacts = {
  needed: List[Int],
  soname: Int?,
  runpath_tag: Int?,
  runpath: Int?,
  auxiliary: List[Int],
  filter: List[Int],
  audit: Int?,
  depaudit: Int?,
  rela_count: Int,
  relative_count: Int,
  plt_count: Int,
  hash: Bool,
  gnu_hash: Bool,
  got_plt: Bool,
  init: Bool,
  fini: Bool,
  init_name: Str,
  fini_name: Str,
  now: Bool,
  origin: Bool,
  global: Bool,
  initfirst: Bool,
  interpose: Bool,
  nodefaultlib: Bool,
  nodump: Bool,
  pie: Bool,
  debug: Bool,
  spare: Int,
  versym: Bool = false,
  verneed: Int = 0,
  verdef: Int = 0,
  android_relocs: Bool = false,
  relr: Bool = false,
  android_relr_tags: Bool = false,
  arrays: Map[Bool] = {},
  static_tls: Bool = false,
  no_open: Bool = false,
  variant_pcs: Bool = false,
  bti: Bool = false,
  pac: Bool = false,
  textrel: Bool = false,
}

pure offset_entry(tag: Int, offset: Int?) -> List[Entry] {
  if offset == null { return [] }
  [Entry(tag: tag, value: Constant(offset ?? 0))]
}

## The entries of a dynamic PIE or shared library, ending with the null entry and the spare ones.
export pure link_entries(facts: LinkFacts) -> List[Entry] {
  var entries: List[Entry] = []
  for offset in facts.needed { entries += [Entry(tag: DT_NEEDED, value: Constant(offset))] }
  if facts.runpath_tag != null {
    entries += [Entry(tag: facts.runpath_tag ?? DT_RUNPATH, value: Constant(facts.runpath ?? 0))]
  }
  entries += offset_entry(DT_SONAME, facts.soname)
  for offset in facts.auxiliary { entries += [Entry(tag: DT_AUXILIARY, value: Constant(offset))] }
  entries += offset_entry(DT_AUDIT, facts.audit)
  entries += offset_entry(DT_DEPAUDIT, facts.depaudit)
  for offset in facts.filter { entries += [Entry(tag: DT_FILTER, value: Constant(offset))] }
  if facts.android_relocs {
    entries += [
      Entry(tag: DT_ANDROID_RELA, value: Address(".rela.dyn")),
      Entry(tag: DT_ANDROID_RELASZ, value: Size(".rela.dyn")),
    ]
  } else if facts.rela_count > 0 {
    entries += [
      Entry(tag: DT_RELA, value: Address(".rela.dyn")),
      Entry(tag: DT_RELASZ, value: Size(".rela.dyn")),
      Entry(tag: DT_RELAENT, value: Constant(RELA_SIZE)),
      Entry(tag: DT_RELACOUNT, value: Constant(facts.relative_count)),
    ]
  }
  if facts.relr {
    if facts.android_relr_tags {
      entries += [
        Entry(tag: DT_ANDROID_RELR, value: Address(".relr.dyn")),
        Entry(tag: DT_ANDROID_RELRSZ, value: Size(".relr.dyn")),
        Entry(tag: DT_ANDROID_RELRENT, value: Constant(WORD_SIZE)),
      ]
    } else {
      entries += [
        Entry(tag: DT_RELR, value: Address(".relr.dyn")),
        Entry(tag: DT_RELRSZ, value: Size(".relr.dyn")),
        Entry(tag: DT_RELRENT, value: Constant(WORD_SIZE)),
      ]
    }
  }
  if facts.plt_count > 0 {
    entries += [
      Entry(tag: DT_JMPREL, value: Address(".rela.plt")),
      Entry(tag: DT_PLTRELSZ, value: Size(".rela.plt")),
      Entry(tag: DT_PLTREL, value: Constant(DT_RELA)),
    ]
  }
  if facts.got_plt { entries += [Entry(tag: DT_PLTGOT, value: Address(".got.plt"))] }
  entries += [
    Entry(tag: DT_SYMTAB, value: Address(".dynsym")),
    Entry(tag: DT_SYMENT, value: Constant(24)),
    Entry(tag: DT_STRTAB, value: Address(".dynstr")),
    Entry(tag: DT_STRSZ, value: Size(".dynstr")),
  ]
  if facts.versym { entries += [Entry(tag: DT_VERSYM, value: Address(".gnu.version"))] }
  if facts.verneed > 0 {
    entries += [
      Entry(tag: DT_VERNEED, value: Address(".gnu.version_r")),
      Entry(tag: DT_VERNEEDNUM, value: Constant(facts.verneed)),
    ]
  }
  if facts.verdef > 0 {
    entries += [
      Entry(tag: DT_VERDEF, value: Address(".gnu.version_d")),
      Entry(tag: DT_VERDEFNUM, value: Constant(facts.verdef)),
    ]
  }
  entries += array_entries(facts.arrays, ".init_array", DT_INIT_ARRAY, DT_INIT_ARRAYSZ)
  entries += array_entries(facts.arrays, ".preinit_array", DT_PREINIT_ARRAY, DT_PREINIT_ARRAYSZ)
  entries += array_entries(facts.arrays, ".fini_array", DT_FINI_ARRAY, DT_FINI_ARRAYSZ)
  if facts.init { entries += [Entry(tag: DT_INIT, value: Defined(facts.init_name))] }
  if facts.fini { entries += [Entry(tag: DT_FINI, value: Defined(facts.fini_name))] }
  if facts.hash { entries += [Entry(tag: DT_HASH, value: Address(".hash"))] }
  if facts.gnu_hash { entries += [Entry(tag: DT_GNU_HASH, value: Address(".gnu.hash"))] }
  if facts.textrel { entries += [Entry(tag: DT_TEXTREL, value: Constant(0))] }
  let flags = (if facts.now { DF_BIND_NOW } else { 0 }) + (if facts.static_tls { DF_STATIC_TLS } else { 0 })
    + (if facts.origin { DF_ORIGIN } else { 0 }) + (if facts.textrel { DF_TEXTREL } else { 0 })
  if flags != 0 { entries += [Entry(tag: DT_FLAGS, value: Constant(flags))] }
  let flags1 = (if facts.pie { DF_1_PIE } else { 0 }) + (if facts.now { DF_1_NOW } else { 0 }) + (if facts.no_open { DF_1_NOOPEN } else { 0 })
    + (if facts.origin { DF_1_ORIGIN } else { 0 }) + (if facts.global { DF_1_GLOBAL } else { 0 })
    + (if facts.initfirst { DF_1_INITFIRST } else { 0 }) + (if facts.interpose { DF_1_INTERPOSE } else { 0 })
    + (if facts.nodefaultlib { DF_1_NODEFLIB } else { 0 }) + (if facts.nodump { DF_1_NODUMP } else { 0 })
  if flags1 != 0 { entries += [Entry(tag: DT_FLAGS_1, value: Constant(flags1))] }
  if facts.variant_pcs { entries += [Entry(tag: DT_AARCH64_VARIANT_PCS, value: Constant(0))] }
  if facts.bti { entries += [Entry(tag: DT_AARCH64_BTI_PLT, value: Constant(0))] }
  if facts.pac { entries += [Entry(tag: DT_AARCH64_PAC_PLT, value: Constant(0))] }
  if facts.debug { entries += [Entry(tag: DT_DEBUG, value: Constant(0))] }
  for _ in range(1 + facts.spare) { entries += [Entry(tag: DT_NULL, value: Constant(0))] }
  entries
}

# The symbol a relocation against an entry's value refers to, and the key that shares one symbol among equal values.
pure target(value: Value) -> object.Symbol {
  let local = object.Symbol(name: "", value: 0, size: 0, bind: abi.STB_LOCAL, kind: abi.STT_SECTION, visibility: 0, place: object.Absolute)
  match value {
    Constant(_) => local
    Address(name) => {...local, place: object.ChunkStart(name)}
    Size(name) => {...local, place: object.ChunkSize(name)}
    Defined(name) => object.Symbol(name: name, value: 0, size: 0, bind: abi.STB_WEAK, kind: 0, visibility: 0, place: object.Undefined)
  }
}

pure key(value: Value) -> Str {
  match value {
    Constant(_) => ""
    Address(name) => f"a:{name}"
    Size(name) => f"s:{name}"
    Defined(name) => f"d:{name}"
  }
}

pure constant(value: Value) -> Int {
  match value {
    Constant(number) => number
    else => 0
  }
}

## The section .dynamic, and _DYNAMIC at its start unless an input defines that name.
export pure part(entries: List[Entry], machine: request.Machine, defined_by_input: Bool, writable: Bool = true) -> Result[linker.Part, failure.LinkError] {
  var contents: List[Bytes] = []
  var symbols: List[object.Symbol] = []
  var known: Map[Int] = {}
  var fills: List[object.Relocation] = []
  for index, entry in entries {
    contents += [pack.field(entry.tag, WORD_SIZE)?, pack.field(constant(entry.value), WORD_SIZE)?]
    if entry.value is Constant(_) { continue }
    let name = key(entry.value)
    if name not in known {
      known[name] = symbols.len()
      symbols += [target(entry.value)]
    }
    fills += [object.Relocation(offset: index * ENTRY_SIZE + WORD_SIZE, kind: pie.absolute_64(machine), symbol: known.get(name) ?? 0, addend: 0)]
  }
  let size = entries.len() * ENTRY_SIZE
  let section_flags = if writable { abi.SHF_ALLOC + abi.SHF_WRITE } else { abi.SHF_ALLOC }
  let section = object.Section(name: SECTION, kind: abi.SHT_DYNAMIC, flags: section_flags, align: WORD_SIZE, entry_size: ENTRY_SIZE, size: size, link: 0, info: 0, data: bytes.concat(contents))
  if !defined_by_input {
    symbols += [object.Symbol(name: TABLE_SYMBOL, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: object.InSection(0))]
  }
  Ok(linker.Part(sections: [section], symbols: symbols, relocations: [fills]))
}
