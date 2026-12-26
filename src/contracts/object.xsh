##! A validated relocatable object. Every index and range in it has been checked by the reader.

use src.contracts.request

## Where a symbol is defined. InObject(object, section) is a section of another object, for contents a pass has moved.
## ChunkStart and ChunkEnd bound the named output section, ChunkSize is its size; only the linker's own object uses them, as it does the image edges:
## ImageStart is the address of the file header, ImageEnd the end of the last loaded section, TextEnd the end of the last
## executable one, DataEnd the end of the last loaded section with contents, BssStart the start of the zero-filled data.
export enum Place { Undefined, Absolute, Common, InSection(Int), InObject(Int, Int), ChunkStart(Str), ChunkEnd(Str), ChunkSize(Str), ImageStart, ImageEnd, TextEnd, DataEnd, BssStart, OrderSymbol(Str), PhysChunkStart(Str), PhysChunkEnd(Str), TlsBlockStart }

## One section header with its contents. NOBITS sections have empty data and a nonzero size.
## A pass discards a section by setting kind to SHT_NULL, size to 0 and data to b"", and emptying its relocations.
export type Section = {name: Str, kind: Int, flags: Int, align: Int, entry_size: Int, size: Int, link: Int, info: Int, data: Bytes}

## One symbol. For Common, value is the required alignment. Hidden names of section symbols are empty.
## `suffix` holds a `.symver` `@@V` suffix, with `name` the base name; it is empty for every other symbol.
## `variant_pcs` is the AArch64 STO_AARCH64_VARIANT_PCS bit of st_other.
## discarded_from names the object whose prevailing COMDAT group replaced this symbol's section.
export type Symbol = {name: Str, value: Int, size: Int, bind: Int, kind: Int, visibility: Int, place: Place, suffix: Str = "", variant_pcs: Bool = false, discarded_from: Int? = null}

## The input relocation a relaxation replaced, kept for --emit-relocs.
export type SourceRelocation = {offset: Int, kind: Int, symbol: Int, addend: Int}

## One RELA entry. symbol indexes the object's own symbol table. source is the entry before a relaxation rewrote its
## instruction sequence, when --emit-relocs keeps that sequence described by the original relocation.
export type Relocation = {offset: Int, kind: Int, symbol: Int, addend: Int, source: SourceRelocation? = null}

## One section group. signature is the name of the symbol its section names. members index the object's sections.
export type Group = {signature: Str, comdat: Bool, members: List[Int]}

## One relocatable object. relocations[i] applies to sections[i]. Symbols below first_global are local.
## is_rust marks an object whose .comment says rustc made it, which decides how legacy names demangle.
export type Object = {
  name: Str,
  machine: request.Machine,
  sections: List[Section],
  symbols: List[Symbol],
  first_global: Int,
  relocations: List[List[Relocation]],
  groups: List[Group] = [],
  is_rust: Bool = false,
}
