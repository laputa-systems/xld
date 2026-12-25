##! The dynamic section, built from a list of typed entries. A value that is an address or a size is a relocation of
##! the linker's object, so the normal relocation pass fills it once the layout is known.

use src.contracts.abi
use src.contracts.failure
use src.contracts.linker
use src.contracts.object
use src.contracts.request
use src.emit.pack
use src.linker.relative
use src.reloc.pie

const ENTRY_SIZE = 16
const WORD_SIZE = 8
## The symbol at the start of the table.
export const TABLE_SYMBOL = "_DYNAMIC"
const STV_HIDDEN = 2

const DT_NULL = 0
const DT_RELA = 7
const DT_RELASZ = 8
const DT_RELAENT = 9
const DT_INIT = 12
const DT_FINI = 13
const DT_DEBUG = 21
const DT_INIT_ARRAY = 25
const DT_FINI_ARRAY = 26
const DT_INIT_ARRAYSZ = 27
const DT_FINI_ARRAYSZ = 28
const DT_FLAGS = 30
const DT_PREINIT_ARRAY = 32
const DT_PREINIT_ARRAYSZ = 33
const DT_RELACOUNT = 1879048185
const DT_FLAGS_1 = 1879048187
const DF_BIND_NOW = 8
const DF_1_NOW = 1
const DF_1_PIE = 134217728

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

pure array_entries(facts: Facts, name: Str, start: Int, size: Int) -> List[Entry] {
  if name not in facts.arrays { return [] }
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
  entries += array_entries(facts, ".init_array", DT_INIT_ARRAY, DT_INIT_ARRAYSZ)
  entries += array_entries(facts, ".preinit_array", DT_PREINIT_ARRAY, DT_PREINIT_ARRAYSZ)
  entries += array_entries(facts, ".fini_array", DT_FINI_ARRAY, DT_FINI_ARRAYSZ)
  if facts.init { entries += [Entry(tag: DT_INIT, value: Defined(facts.init_name))] }
  if facts.fini { entries += [Entry(tag: DT_FINI, value: Defined(facts.fini_name))] }
  if facts.now { entries += [Entry(tag: DT_FLAGS, value: Constant(DF_BIND_NOW))] }
  entries += [Entry(tag: DT_FLAGS_1, value: Constant(DF_1_PIE + (if facts.now { DF_1_NOW } else { 0 })))]
  entries += [Entry(tag: DT_DEBUG, value: Constant(0))]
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
export pure part(entries: List[Entry], machine: request.Machine, defined_by_input: Bool) -> Result[linker.Part, failure.LinkError] {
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
  let section = object.Section(name: SECTION, kind: abi.SHT_DYNAMIC, flags: abi.SHF_ALLOC + abi.SHF_WRITE, align: WORD_SIZE, entry_size: ENTRY_SIZE, size: size, link: 0, info: 0, data: bytes.concat(contents))
  if !defined_by_input {
    symbols += [object.Symbol(name: TABLE_SYMBOL, value: 0, size: 0, bind: abi.STB_GLOBAL, kind: 0, visibility: STV_HIDDEN, place: object.InSection(0))]
  }
  Ok(linker.Part(sections: [section], symbols: symbols, relocations: [fills]))
}
