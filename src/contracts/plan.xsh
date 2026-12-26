##! The link between parsing and writing: which definition each reference uses, and where everything goes.

use src.contracts.object
use src.contracts.request

## The symbol that defines a name: symbols[symbol] of objects[object].
export type Site = {object: Int, symbol: Int}

## The result of symbol resolution. sites maps each global name that is defined to its definition.
## `allow_undefined` lets an undefined reference without a definition resolve to null instead of failing.
## slots numbers the symbols that have a global offset table slot, in order of first reference. src/linker/got.xsh
## builds the keys: "g:" and the name for a global, "l:", the object's index, ":" and the index for a local symbol.
## The result of symbol resolution. sites maps each global name that is defined to its definition.
## slots numbers the symbols that have a global offset table slot, in order of first reference. src/linker/got.xsh
## builds the keys: "g:" and the name for a global, "l:", the object's index, ":" and the index for a local symbol.
## imports names the global symbols a shared library supplies, so a reference to one is not undefined.
## plt numbers the procedure linkage table entries a shared output keeps for its own preemptible definitions.
## output_kind tells relocation which output it is patching, so dynamic TLS keeps its dynamic form.
## allow_undefined lets a reference that nothing defines link, as `--nodefaultlib`-style policies ask.
## localized names the symbols a version script made local, which .symtab writes as local symbols.
## relax permits a GOT load whose target is linked into this output to be rewritten to a direct reference.
export type Resolution = {objects: List[object.Object], sites: Map[Site], slots: Map[Int] = {}, imports: Map[Bool] = {}, plt: Map[Site] = {}, output_kind: request.OutputKind = request.Static, allow_undefined: Bool = false, localized: Map[Bool] = {}, relax: Bool = true}

## One input section at an offset inside its output section.
export type Piece = {object: Int, section: Int, offset: Int}

## One output section. entry_size is the size of a table's entries, else 0. NOBITS sections have a file offset but no file contents.
## contents is the section's literal bytes when no input section holds them, as for `.gnu_debuglink`. link and info are the
## section header's sh_link and sh_info: a relocation section names its symbol table and the section it relocates.
export type Chunk = {name: Str, kind: Int, flags: Int, align: Int, address: Int, offset: Int, size: Int, pieces: List[Piece], entry_size: Int = 0, contents: Bytes? = null, link: Int = 0, info: Int = 0}

## One program header. physical is the load address when it differs from the run-time address.
export type Segment = {kind: Int, flags: Int, offset: Int, address: Int, file_size: Int, memory_size: Int, align: Int, physical: Int? = null}

## A range extension thunk entry the linker owns inside an output chunk: its synthetic symbol, its chunk-relative
## offset, final address and destination, and its instruction bytes.
export type Thunk = {name: Str, chunk: Int, offset: Int, address: Int, target: Int, bytes: Bytes}

## The complete layout. addresses[object][section] is null for a section that is not in memory. positions[object][section]
## is the offset inside its output section of a section that is in the file but not in memory, such as debug information,
## and null for every other section. ordered marks a layout where --section-order placed the headers and chunks;
## ehdr_address and phdr_address are their run-time addresses, phdr_offset the file offset of the program header table,
## and order_symbols the addresses --section-order symbols name. thunks lists the range extension thunks the linker owns.
## plt_bti and plt_pac mark PLT entries with an AArch64 BTI landing pad or pointer authentication. plt_endbr names the
## canonical PLT entries, whose address is taken, so x86-64 entries start with endbr64.
export type Layout = {
  chunks: List[Chunk],
  segments: List[Segment],
  addresses: List[List[Int?]],
  file_size: Int,
  positions: List[List[Int?]] = [],
  thunks: List[Thunk] = [],
  ordered: Bool = false,
  ehdr_address: Int = 0,
  phdr_address: Int = 0,
  phdr_offset: Int = 64,
  ehdr_alloc: Bool = true,
  phdr_alloc: Bool = true,
  order_symbols: Map[Int] = {},
  plt_bti: Bool = false,
  plt_pac: Bool = false,
  plt_endbr: Map[Bool] = {},
}
