##! A validated relocatable object. Every index and range in it has been checked by the reader.

use src.contracts.request

## Where a symbol is defined. InObject(object, section) is a section of another object, for contents a pass has moved.
## ChunkStart and ChunkEnd bound the named output section; only the linker's own object uses them.
export enum Place { Undefined, Absolute, Common, InSection(Int), InObject(Int, Int), ChunkStart(Str), ChunkEnd(Str) }

## One section header with its contents. NOBITS sections have empty data and a nonzero size.
## A pass discards a section by setting kind to SHT_NULL, size to 0 and data to b"", and emptying its relocations.
export type Section = {name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, size: Int, link: Int, info: Int, data: Bytes}

## One symbol. For Common, value is the required alignment. Hidden names of section symbols are empty.
export type Symbol = {name: Str, value: Int, size: Int, bind: Int, kind: Int, visibility: Int, place: Place}

## One RELA entry. symbol indexes the object's own symbol table.
export type Relocation = {offset: Int, kind: Int, symbol: Int, addend: Int}

## One section group. signature is the name of the symbol its section names. members index the object's sections.
export type Group = {signature: Str, comdat: Bool, members: List[Int]}

## One relocatable object. relocations[i] applies to sections[i]. Symbols below first_global are local.
export type Object = {
  name: Str,
  machine: request.Machine,
  sections: List[Section],
  symbols: List[Symbol],
  first_global: Int,
  relocations: List[List[Relocation]],
  groups: List[Group] = [],
}
