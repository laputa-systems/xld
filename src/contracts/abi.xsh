##! ELF64 constants, named as in the generic ABI and the processor supplements.

## Section types.
export const SHT_NULL = 0
## Program-defined contents.
export const SHT_PROGBITS = 1
## Symbol table.
export const SHT_SYMTAB = 2
## String table.
export const SHT_STRTAB = 3
## Relocations with addends.
export const SHT_RELA = 4
## Dynamic linking information.
export const SHT_DYNAMIC = 6
## Notes.
export const SHT_NOTE = 7
## Occupies no file space.
export const SHT_NOBITS = 8
## Relocations without addends.
export const SHT_REL = 9
## Constructor pointers.
export const SHT_INIT_ARRAY = 14
## Destructor pointers.
export const SHT_FINI_ARRAY = 15
## Pre-constructor pointers.
export const SHT_PREINIT_ARRAY = 16
## Section group.
export const SHT_GROUP = 17
## Extended section indices.
export const SHT_SYMTAB_SHNDX = 18

## Writable at run time.
export const SHF_WRITE = 1
## Occupies memory at run time.
export const SHF_ALLOC = 2
## Executable.
export const SHF_EXECINSTR = 4
## May be merged.
export const SHF_MERGE = 16
## Holds NUL-terminated strings.
export const SHF_STRINGS = 32
## Member of a section group.
export const SHF_GROUP = 512
## Thread-local storage.
export const SHF_TLS = 1024
## Compressed contents.
export const SHF_COMPRESSED = 2048
## Kept by section garbage collection.
export const SHF_GNU_RETAIN = 2097152
## Left out of executables and shared objects.
export const SHF_EXCLUDE = 2147483648

## The highest section table count ELF64 can address without the extension: 65279.
export const MOST_OUTPUT_SECTIONS = 65279

## Undefined symbol.
export const SHN_UNDEF = 0
## First reserved section index.
export const SHN_LORESERVE = 65280
## Absolute symbol.
export const SHN_ABS = 65521
## Common symbol.
export const SHN_COMMON = 65522
## The index is in the SHT_SYMTAB_SHNDX section.
export const SHN_XINDEX = 65535

## Local binding.
export const STB_LOCAL = 0
## Global binding.
export const STB_GLOBAL = 1
## Weak binding.
export const STB_WEAK = 2
## Function symbol.
export const STT_FUNC = 2
## Section symbol.
export const STT_SECTION = 3
## Thread-local symbol.
export const STT_TLS = 6
## Indirect function.
export const STT_GNU_IFUNC = 10

## Loadable segment.
export const PT_LOAD = 1
## Dynamic linking information.
export const PT_DYNAMIC = 2
## Program interpreter.
export const PT_INTERP = 3
## Auxiliary notes.
export const PT_NOTE = 4
## The program header table itself.
export const PT_PHDR = 6
## Thread-local storage template.
export const PT_TLS = 7
## The table that finds frame records.
export const PT_GNU_EH_FRAME = 1685382480
## Stack permissions.
export const PT_GNU_STACK = 1685382481
## Pages that become read-only once the program is relocated.
export const PT_GNU_RELRO = 1685382482
## The `.note.gnu.property` section.
export const PT_GNU_PROPERTY = 1685382483
## Random data seeded by a loader.
export const PT_OPENBSD_RANDOMIZE = 1705237478
## AArch64 processor attributes.
export const SHT_AARCH64_ATTRIBUTES = 1879048195
## Executable segment.
export const PF_X = 1
## Writable segment.
export const PF_W = 2
## Readable segment.
export const PF_R = 4
