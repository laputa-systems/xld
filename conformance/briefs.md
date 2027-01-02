# Briefs

One section per unit of `units.tsv`. `make brief UNIT=name` prints it with the unit's row. General rules are in `docs/hillclimb.md`.

## options

Outcome: `src/cli/arguments.xsh` recognizes every option the donor recognizes, and turns it into typed fields of `Request`.

Donor: `.work/src/mold/elf/cmdline.rs`. Read all of it, including which options take a joined value, a separate value, one dash or two.

- Extend `src/contracts/request.xsh`. Prefer an enum to several booleans (`output_kind: Static | StaticPie | Pie | Shared | Relocatable`; `build_id: NoId | Sha1 | Sha256 | Uuid | Hex(Bytes)`; `strip: KeepAll | StripDebug | StripAll`). Every new field has a default, so callers keep working.
- `Input` becomes: `File(Str)`, `Library(Str)`, `StartGroup`, `EndGroup`, and `State(InputState)` or an equivalent that records `--whole-archive`, `--as-needed`, `-Bstatic`, `--push-state` at their position. Keep a separate list for `-L` paths. `src/io/files.xsh` must still compile: make it refuse the variants it cannot load yet with `failure.unsupported`.
- Three classes of option. (1) Safe to accept and drop: those the donor itself ignores, and `-plugin X`, `-plugin-opt=X`, `-EL`, `-X`, `--sort-common`, `-O1`, thread counts, color. List them in one table named IGNORED. (2) Parsed into a field that a later unit implements. The field must have one place in `src/link.xsh` that refuses a non-default value by name: write `pure refuse_unimplemented(wanted) -> Result[Unit, LinkError]` there, one line per field, so the unit that implements it deletes that line. An accepted option that silently does nothing is a defect. (3) Unknown: `unknown command line option: --foo`, as the donor words it.
- GCC passes `-z now -z relro --hash-style=gnu --build-id --eh-frame-hdr --as-needed` on nearly every link. Do refuse those that change the output and are not implemented; `--eh-frame-hdr`, `--hash-style`, `-z now` and `-z relro` have no effect on a non-PIE static link without the matching tables, so refuse them only for other output kinds. `--build-id` is refused until its unit lands.
- `-static` with `-m` is the current default behavior and must keep passing.

Tests: `tests/cli/arguments_test.xsh` calls `arguments.parse` on argument lists and compares the typed result: joined and separate forms, repeated options, `-l` order relative to files, push/pop state, every class above, and missing values.

You may also change `src/link.xsh` and `src/io/files.xsh`.

## inputs

Outcome: archives, `-L`/`-l`, groups and whole-archive select the same objects as the donor.

Donor: `.work/src/mold/elf/input_files.rs`, the archive handling in `elf/driver.rs` or `elf/passes.rs` (search for `whole_archive`, `is_alive`, `mark_live`).

- `src/archive/` already lists members. `src/io/files.xsh` owns all reads. Put the decision of which members to load in a pure module `src/resolve/select.xsh`, so tests can call it without files.
- mold's rule differs from GNU ld: archive members are selected by reachability from the live objects, regardless of command-line order, then ordered by command-line position. A member is pulled by an undefined strong reference, not by a weak one. Among several definitions, the one with the best rank wins: strong definition in a live object, then weak, then archive members by position.
- Members never pulled in must not appear in the output or be fully parsed twice. Parsing all of musl's libc takes 2 seconds, so index archives by their symbol table when they have one.
- `-lfoo` tries `libfoo.so` then `libfoo.a` in each directory; with `-static` only `libfoo.a`; `-l:name` is exact. Failure text: `library not found: foo`.
- Thin archives read members relative to the archive's directory.

## archive-reader

Outcome: `src/archive/reader.xsh` parses a System V / GNU archive from bytes.

Export `pure members(name: Str, data: Bytes) -> Result[List[Member], failure.LinkError]` with `type Member = {name: Str, offset: Int, size: Int, data: Bytes, external: Bool}`, and `pure symbol_index(name: Str, data: Bytes) -> Result[List[Entry]?, failure.LinkError]` with `type Entry = {symbol: Str, member_offset: Int}` for the `/` and `/SYM64/` index members (null when the archive has none). `external` marks a thin archive's member, whose data is empty and must be read from `name`.

- Magic `!<arch>\n` or `!<thin>\n`. Headers are 60 bytes: name 16, date 12, uid 6, gid 6, mode 8, size 10, end `\x60\n`. Members start on even offsets.
- Names: `foo.o/`; `/123` is an offset into the `//` member, ending at `/\n`; also accept BSD `#1/LEN`, whose name is the first LEN bytes of the contents. Skip `/`, `//`, `/SYM64/` and `__.SYMDEF` as members. Index integers are big-endian.
- Nothing in the file is trusted. A size that is not decimal, a member past the end, a long name past its table, a truncated header, or an index offset that is not a member is `failure.malformed`.
- See `src/elf/object.xsh` for the style. Donor: `.work/src/mold/common/archive_file.rs`.

Tests build archives as byte literals: empty, one and two members, odd size padding, long names, BSD names, thin, both index forms, and each malformed case.

## reloc-amd64

Outcome: `src/reloc/amd64.xsh` computes every relocation type in `conformance/vectors/x86_64.tsv` exactly as the donor.

The check prints the types that are missing and each wrong field with its operands. The missing ones are plain widths of S + A and S + A - P: R_X86_64_8, 16, PC8, PC16, PC64. Copy the pattern of the implemented types.

Ranges differ by type, and the vectors include the boundary values: signed for PC types, signed or unsigned acceptance for 8 and 16 bits, unsigned for R_X86_64_32, signed for 32S. The donor source is `.work/src/mold/elf/arch/` (the x86_64 file).

Then add `tests/reloc/amd64_test.xsh` for what the vectors do not state: `width` of an unknown type is null, and an out-of-range error names the value and the allowed range.

## reloc-arm64

Outcome: `src/reloc/arm64.xsh` computes every relocation type in `conformance/vectors/aarch64.tsv` exactly as the donor.

About 20 types are missing: the MOVW groups (UABS G0 to G3, their NC forms, SABS), PREL16/32/64, ABS16, TSTBR14, CONDBR19, LD_PREL_LO19, ADR_PREL_LO21 and similar. The check prints the list.

- `before` is the instruction word before relocation. Clear the immediate field, then insert the new one; do not assume the field is zero.
- XSH has no hex literals. Compute decimal or octal (`0o`) masks carefully, name each as a constant, and let the vectors check them.
- SABS types change the instruction between MOVZ and MOVN depending on the sign.
- NC types do not check overflow. The others do, with ranges from the Arm ELF ABI (the donor's `elf/arch/` arm64 file states them).
- TLS and GOT types are not in this unit.

Add `tests/reloc/arm64_test.xsh` for misaligned load/store offsets and out-of-range messages.

## reader

Outcome: `src/elf/object.xsh` reads every valid relocatable object the lab's compilers produce, and rejects every broken one with a typed failure instead of a runtime error.

- Implement extended section numbering: when `e_shnum` is 0 the count is section 0's size; when `e_shstrndx` is 0xffff the index is section 0's link; symbols with SHN_XINDEX take their section from SHT_SYMTAB_SHNDX.
- Names that are not UTF-8 are refused now. Real objects may have them, but `Str` must be UTF-8. Decode them with a reversible escape in one function, documented with `##`, so distinct names stay distinct; add the inverse function for the writer.
- Section headers of kind SHT_GROUP: stop refusing them. Read each group into a new field `groups: List[Group] = []` of `object.Object` with `type Group = {signature: Str, comdat: Bool, members: List[Int]}` (the signature is the name of symbol `info` in the symbol table `link`; for a section symbol it is the section's name). COMDAT groups must still not produce a wrong link: in `src/link.xsh` refuse objects with COMDAT groups by name until the `comdat` unit lands. You may change `src/contracts/object.xsh` for this.
- Many malformed inputs share a cause. Write `tests/elf/fuzz_test.xsh`: build one small valid object with bytes helpers, then for each byte offset of its headers and tables set 0, 1, 127, 128 and 255 and call `object.parse`. The result must be Ok or Err, never a runtime error. Truncate at every length as well.
- Put the object builder in `tests/elf/build.xsh` with a small typed interface; later units reuse it.

You may change `src/contracts/object.xsh` and `src/link.xsh`.

## comdat

Outcome: of all COMDAT groups with one signature, only the first in input order is kept.

Write `src/resolve/comdat.xsh` with `pure deduplicate(objects: List[object.Object]) -> List[object.Object]` and call it in `src/link.xsh` before `symbols.resolve`. Remove the refusal there.

- `object.Object.groups` lists the groups. Discard the members of a losing group as `src/contracts/object.xsh` describes, and make symbols defined in a discarded section Undefined, so they resolve to the kept copy.
- Relocation sections for discarded sections vanish with them. A relocation in a kept section that refers to a *local* symbol in a discarded section is an error in loaded sections, but resolves to 0 in debug sections (sections without SHF_ALLOC) and `.eh_frame`.
- Old-style `.gnu.linkonce.` sections are not in this unit.

Tests: `tests/resolve/comdat_test.xsh` with hand-built objects: first wins, groups that are not COMDAT stay, two signatures, order.

## symtab

Outcome: outputs have section headers, `.symtab`, `.strtab` and `.shstrtab`, and `-s` leaves the symbol table out. Many other checks read section headers, so this unit comes early.

- `src/emit/image.xsh` writes segments only. Add the section header table at the end of the file, and make `e_shoff`, `e_shnum` and `e_shstrndx` right. One header per output chunk, plus the tables.
- Put table construction in `src/emit/symbols.xsh` and `src/emit/sections.xsh`, pure and tested. String tables deduplicate whole strings; suffix sharing is not needed.
- Order as the donor: null, then local symbols by object, then globals. `sh_info` of `.symtab` is the index of the first global. Skip section symbols, symbols of discarded sections, and `.L` names. Undefined weak symbols are kept with SHN_UNDEF. Values are final addresses; `st_shndx` is the output section.
- Sections with more than 65,279 entries: refuse by name.
- The verifier `dev/lab/verify.xsh` runs on every ladder link; read what it requires of section headers.
- `-s` and `--strip-all`: if `options` has not landed, add the smallest parsing for them.

## boundary-symbols

Outcome: the linker defines the standard symbols, and constructor arrays run in priority order.

- `src/linker/boundaries.xsh` defines only `__start_X` and `__stop_X`. Add `__ehdr_start`, `__executable_start`, `__dso_handle`, `__bss_start`, `_end`/`end`, `_etext`/`etext`, `_edata`/`edata`, `__init_array_start/_end`, `__fini_array_start/_end`, `__preinit_array_start/_end`, `__rela_iplt_start/_end`, `__global_pointer$` is not needed. Define a name only if an input refers to it and none defines it.
- Some mark a segment's edge or the image's start, not a named section. Add variants to `object.Place` for them, for example `ImageStart`, `ImageEnd`, `TextEnd`, `DataEnd`, and handle them in `arrange.symbol_address`. A missing `.init_array` makes start equal end: that is not an error.
- `.init_array`, `.fini_array` and `.preinit_array` input sections (types 14, 15, 16) are refused today. Admit them into writable chunks of the same type. Names with a priority (`.init_array.200`) merge into `.init_array` ordered by the number, and those without a number come last. `.ctors`/`.dtors` are not in this unit.
- Donor: search `.work/src/mold/elf/` for `__init_array_start` and `get_init_fini_priority`.

## got

Outcome: relocations that go through the global offset table work in static links. TLS, PLT and dynamic units build on this design.

- `src/linker/got.xsh` returns a `linker.Part`: section `.got` (PROGBITS, ALLOC+WRITE, align 8, 8 bytes per slot) with one absolute 64-bit relocation (R_X86_64_64 or R_AARCH64_ABS64) per slot against the symbol. The normal relocation pass then fills it.
- Each processor module exports `pure reference(kind: Int) -> Reference` with `export enum Reference { Address, Slot, ... }` in `src/contracts/relocation.xsh`. `Slot` means the operand S is the address of the symbol's slot. Then R_X86_64_GOTPCREL, GOTPCRELX and REX_GOTPCRELX are PC32 with S = slot, and R_AARCH64_ADR_GOT_PAGE and LD64_GOT_LO12_NC are the page and low-12 forms with S = slot. Also R_X86_64_GOTPCREL64, GOTOFF64, GOTPC32 and PLT32: PLT32 to a defined symbol is a direct call.
- Record slots in `plan.Resolution` (a new field with a default), keyed so that a local symbol of an object and a global name cannot collide. Global references from different objects share one slot. Slots are numbered in order of first reference: the output must not depend on map iteration.
- An undefined weak symbol's slot holds 0.
- Relaxing GOT loads into direct addressing is a later optimization, not in this unit.

## static-musl

Outcome: a C program linked with static musl prints through stdio.

The link pulls about 100 members from `libc.a` and `libgcc.a`. Each failure names the next missing feature; run `sh dev/lab.sh sh dev/lab/try.sh xld x86_64 tests/ladder/40-musl-hello.sh` to see it, and do both machines. Expected: section types, `.init`/`.fini` concatenated in input order with their alignment, `_DYNAMIC` and similar weak references, IRELATIVE bounds, `.eh_frame`, `.tdata`/`.tbss` in members (coordinate with `tls-static`: implement only what this program needs).

Report the link time from `time` in the commit body. If it exceeds 10 seconds, say which stage dominates.

## tls-static

Outcome: thread-local variables work in static executables on both processors. Depends in practice on `static-musl`: if that has not landed, write the layout and relocation part with native tests, then merge main when it lands.

- `.tdata` and `.tbss` form one PT_TLS segment. `.tbss` takes addresses in the TLS template but no address space after it: the next section starts where `.tdata` ended.
- The thread pointer offset: amd64 is variant 2 (`S + A - end of the aligned TLS block`, negative); arm64 is variant 1 (`S + A - start of the TLS block + 16`, with the 16 rounded up to the block's alignment).
- Relocations: amd64 TPOFF32, TPOFF64, GOTTPOFF, and the TLSGD, TLSLD, DTPOFF32, GOTPC32_TLSDESC and TLSDESC_CALL sequences. In a static executable the donor relaxes those to local-exec by rewriting instructions: do the same. arm64: TLSLE_ADD_TPREL_HI12, LO12, LO12_NC, TLSIE_ADR_GOTTPREL_PAGE21, TLSIE_LD64_GOTTPREL_LO12_NC, the TLSDESC group and TLSGD.
- Slots for initial-exec hold the offset, not an address: extend the `Reference` enum of `src/contracts/relocation.xsh`.
- Donor: `.work/src/mold/elf/tls.rs` and the arch files.

## static-pie

Outcome: `-static -pie` (and `-static-pie`) writes an ET_DYN file that relocates itself.

- Base address 0. Each absolute 64-bit relocation against a symbol with an address becomes an entry of `.rela.dyn` (R_X86_64_RELATIVE 8, R_AARCH64_RELATIVE 1027) with the address as addend; also for GOT slots. A narrower absolute relocation is an error that names `-fPIC`, worded as the donor.
- `src/linker/dynamic.xsh` builds `.dynamic` for this case: RELA, RELASZ, RELAENT, RELACOUNT, INIT_ARRAY and its size, FINI_ARRAY, FLAGS_1 with PIE, DEBUG, NULL. The later dynamic units extend it, so build it from a list of typed entries whose values can be a constant, the address of a chunk, or the size of a chunk. PT_DYNAMIC and `_DYNAMIC`.
- PT_GNU_RELRO covers `.dynamic`, `.got`, `.init_array`, `.fini_array` and `.data.rel.ro`. These come first in the writable segment, and the region ends on a page boundary.
- No PT_INTERP. `-z text` refuses relocations in read-only sections.

## merge-strings

Outcome: equal entries of mergeable sections (SHF_MERGE, with or without SHF_STRINGS) become one.

- `src/layout/merge.xsh`: a pure function over objects. Group input sections by output name, flags, type and entry size. Split into entries (NUL-terminated of `entry_size` width, or fixed size), keep the first of each in input order, honoring alignment.
- The merged section belongs to the linker's object: return a `linker.Part`. Originals are discarded (see `src/contracts/object.xsh`), and symbols defined in them move with `Place.InObject`.
- Relocations against a *section symbol* use the addend to pick the entry; against a named symbol the symbol's value picks it and the addend is added afterwards. Mapping an entry to its new offset is therefore done per relocation: rewrite such relocations to refer to a new local symbol of the same object.
- For PC-relative amd64 relocations against section symbols the addend includes the distance to the next instruction (usually -4). The donor subtracts it; read `get_fragment` and its callers in `.work/src/mold/elf/`.
- Sections with relocations of their own, or a size that is not a multiple of the entry size, are not merged.

Tests: `tests/layout/merge_test.xsh`, including empty strings, wide strings, alignment and unterminated data.

## gc

Outcome: `--gc-sections` discards sections that nothing reachable refers to.

- `src/resolve/gc.xsh`, pure: given the resolution and the request, return the objects with unreachable sections discarded (`src/contracts/object.xsh` says how). Call it in `src/link.xsh` after resolution and before undefined symbols are reported, since a dead section may refer to a missing symbol.
- Roots: the entry symbol, `-u` symbols, SHF_GNU_RETAIN sections, `.init`, `.fini`, `.init_array*`, `.fini_array*`, `.preinit_array*`, `.ctors*`, `.dtors*`, SHT_NOTE, sections whose name is a C identifier when `__start_`/`__stop_` of it is referenced, and everything not SHF_ALLOC. `.eh_frame` is kept but does not keep the functions it describes.
- `--print-gc-sections` prints `removing unused section FILE:(SECTION)`: match the donor's text.
- Use a work list, not recursion.
- Donor: `.work/src/mold/elf/gc_sections.rs`.

## debug

Outcome: sections that are not loaded (debug information, `.comment`) are written to the file and relocated; `--strip-debug` drops debug sections only.

- `arrange.xsh` refuses sections without SHF_ALLOC. Give them chunks with address 0 after all loaded chunks, in no segment. `Layout.addresses` is null for them, and a symbol in one resolves to its offset in the chunk.
- `src/reloc/apply.xsh` needs a base for them: place P is the offset in the output section.
- A debug relocation against a discarded section writes 0, except in `.debug_loc` and `.debug_ranges`, where it writes 1. See the tombstone comment in the donor's `input_sections.rs`.
- `.comment` is mergeable strings; until `merge-strings` lands, concatenating it is fine.
- `dev/lab/verify.xsh` allows sections outside segments only when they lack SHF_ALLOC.

## eh-frame

Outcome: `.eh_frame` drops records of discarded functions and shares equal CIEs, and `--eh-frame-hdr` adds the sorted search table.

- `src/linker/ehframe.xsh`: parse each input `.eh_frame` into records (4-byte length, 4-byte id; id 0 is a CIE; a zero length ends the section; the 0xffffffff 64-bit form is refused by name). An FDE's first relocation names its function: drop the FDE if that section was discarded.
- Emit one merged `.eh_frame` as a `linker.Part` with the relocations carried over, CIE pointers rewritten, equal CIEs (bytes and relocations) shared, and a final zero word.
- `.eh_frame_hdr`: version 1, encodings 0x1b, 0x03, 0x3b, the pointer to `.eh_frame`, the count, then (function, FDE) pairs relative to the header, sorted by address. Its contents depend on final addresses, so `src/emit/image.xsh` needs a step that computes a section's bytes after layout. Its size is known earlier: 12 + 8 per FDE. PT_GNU_EH_FRAME covers it.
- Donor: search `.work/src/mold/elf/` for `EhFrame`.
- Hand-built tests in `tests/linker/ehframe_test.xsh`, including truncated records.

## relocatable

Outcome: `-r` combines objects into one relocatable object.

- A separate, short path: `src/emit/relocatable.xsh`. No segments, no address assignment, no entry. Input sections with the same name, type and flags are concatenated (COMDAT group members are not combined); relocations are kept with offsets, symbol indices and section-symbol addends adjusted.
- Symbols: one symbol table, locals first; undefined and common symbols stay; section symbols one per output section.
- Common symbols stay common. Groups are written back as SHT_GROUP.
- The result must link with xld and pass `dev/lab/verify.xsh`.
- Donor: search `.work/src/mold/elf/` for `relocatable`.

## defsym

Outcome: `--defsym=NAME=VALUE` defines a number or an alias, and `-u NAME` pulls an archive member.

- The value is decimal, `0x` hex, or a symbol name. An alias resolves to the other symbol's place. Undefined target: `--defsym: undefined symbol: NAME`, as the donor.
- Definitions are a `linker.Part` in `src/linker/defsym.xsh`; they beat definitions from inputs.
- `-u` adds an undefined reference that counts for archive selection and as a root for section garbage collection, and is not an error when nothing defines it.

## response-files

Outcome: `@FILE` on the command line is replaced by the arguments in the file.

- `src/cli/response.xsh`: `pure split(text: Str) -> Result[List[Str], failure.LinkError]`: whitespace separates, single and double quotes group, a backslash escapes the next character. An unclosed quote is an error.
- Reading is an effect, so it goes through `src/io/files.xsh`. Nested `@FILE` is expanded; a file that includes itself, directly or not, is refused.
- An argument `@name` whose file does not exist stays as it is.
- Donor: `.work/src/mold/common/response_file.rs`.

## build-id

Outcome: `--build-id` in all forms: none, fast (the bare form), md5 (as the donor treats it), sha1, sha256, uuid and `0xHEX`.

- A `linker.Part` with `.note.gnu.build-id` (SHT_NOTE, ALLOC, align 4): name size 4, descriptor size, type 3, `GNU\0`, then the zeroed ID.
- After the whole image is built, hash it with the ID zeroed and write the ID in place. Look for hashing in `xsht api`. If SHA-1 is missing, use SHA-256 truncated to 20 bytes: the ID is opaque, and say so in the `##` comment.
- `uuid` must not make other output nondeterministic. The XSH purity rules allow randomness only in `src/io/`.
- PT_NOTE covers note sections: one segment per run of adjacent notes with equal alignment.

## tables

Outcome: `src/dynamic/hash.xsh` builds the two symbol hash tables of a dynamic output from a list of names.

- `export pure sysv(names: List[Str]) -> Result[Bytes, failure.LinkError]`: names in dynamic symbol table order, where index 0 is the null symbol.
- `export pure gnu_order(names: List[Str]) -> List[Int]`: the order GNU hash requires (sorted by bucket, stable), and `export pure gnu(names: List[Str], first_index: Int) -> Result[Bytes, failure.LinkError]` for names already in that order. Bloom filter words are 64-bit; use the donor's bucket count and bloom sizes.
- Donor: search `.work/src/mold/elf/` for `GnuHash` and `HashSection`.
- Hashes are 32-bit and wrap: use the word operations of `xsht api`.
- Tests: known hashes (GNU `printf` is 0x156b2bb8, SysV `printf` is 0x077905a6), and a lookup function written in the test that walks the table as a loader does and finds every name and no absent one.

## script-parser

Outcome: `src/script/` parses the linker script subset that the donor supports into typed commands. It does not apply them.

- Donor: `.work/src/mold/elf/linker_script.rs`. Same commands, same refusals: INPUT, GROUP, AS_NEEDED, OUTPUT_FORMAT, OUTPUT_ARCH, SEARCH_DIR, OUTPUT, ENTRY, EXTERN, VERSION, INCLUDE as the donor treats it, and assignments of symbols.
- `src/script/tokens.xsh` (comments, quoted strings, line numbers) and `src/script/parse.xsh` with `export enum Command { ... }`.
- Errors carry the file name and line: `NAME:LINE: message`.
- Refuse SECTIONS, MEMORY and PHDRS by name.

## version-script-parser

Outcome: `src/version/` parses version scripts and dynamic lists, and matches names against them.

- `parse(name, text)` gives a list of versions: name, parent names, global patterns, local patterns. Patterns inside `extern "C++" { }` are marked. Anonymous versions are allowed only alone.
- `parse_dynamic_list(name, text)` for `{ foo; bar*; };`.
- `matcher`: an exact name beats a wildcard, a later wildcard beats an earlier one, and `*` alone has the lowest priority. Confirm each rule in the donor and cite the function in the test name. Globs: `*`, `?`, `[abc]`, `[!abc]`, ranges, backslash.
- Globs must not take exponential time on patterns such as `*a*a*a*b`.
- Donor: search `.work/src/mold/` for `version_script`, `glob` and `dynamic_list`.

## demangle

Outcome: `src/demangle/` turns Itanium C++ and Rust (legacy and v0) names into the text the donor prints in diagnostics.

- `export pure demangle(name: Str) -> Str` returns the input when it is not a mangled name or is malformed. Never fail; bound recursion (depth 256) and output length (64 KiB).
- C++: nested names, templates, substitutions, builtin types, qualifiers, pointers, references, function types, operators, constructors and destructors, special names (`_ZTV`, `_ZGV`), local names, ABI tags, literals in templates.
- Get expected texts from the lab: `sh dev/lab.sh llvm-cxxfilt _ZN3foo3barEv`. Save at least 80 pairs in `tests/demangle/names.tsv`, taken from names in the donor's tests and libstdc++ style names you write yourself.

## thunks-plan

Outcome: a pure planner for arm64 range extension thunks, before it is connected to layout.

- Input: section sizes and alignments in order, and the calls (section, offset, target) with targets as section plus offset. Output: where each thunk group goes, which targets it holds, and which calls use it.
- A call reaches 128 MiB each way. The donor groups sections in batches and puts a thunk after a batch; read `.work/src/mold/elf/` for `thunk` and use its distances.
- An entry is 12 bytes: `adrp x16; add x16, x16, lo; br x16`. Entries align to 16.
- The plan must be stable: inserting thunks moves later sections, so verify every call after the plan, and test boundary distances exactly.

## dynamic-read

Outcome: `src/elf/shared.xsh` reads a shared library as a link input.

- `parse(name, data, limits)` gives: soname (DT_SONAME, or null), needed names, machine, and the dynamic symbols with name, version, whether it is the default version (`foo@@V`) or hidden (`foo@V`), value, size, kind, binding, visibility, whether undefined, and the alignment and writability of its section (copy relocations need them).
- Read `.dynsym` and versions through section headers, as the donor does (`SharedFile` in `input_files.rs`): `.gnu.version`, `.gnu.version_d`.
- Every offset and count is checked, as in `src/elf/object.xsh`. Reuse `src/elf/fields.xsh`.
- The tests build a small library image in bytes. Also run it once over the lab's `libc.so` and state the counts in the commit body.

## plt-code

Outcome: `src/dynamic/plt.xsh` encodes the procedure linkage table for both processors, before anything links against a library.

- Pure functions that take addresses and return bytes: the header (`.plt` entry 0), one lazy entry, one `.plt.got` entry (for a symbol that already has a GOT slot), and the initial contents of `.got.plt` (three reserved words, the first holding the address of `.dynamic`, then one word per entry that points back into the PLT). Export the sizes as constants.
- Check every displacement: 32-bit PC-relative on x86_64, ADRP page range on arm64. Out of range is `failure.LinkError.Overflow`.
- Donor: `write_plt_header`, `write_plt_entry`, `write_pltgot_entry` in `.work/src/mold/elf/arch/x86_64.rs` and `arm64.rs`, `chunks/gotplt.rs`. Use the donor's default forms (x86_64 entries carry `endbr64`; the donor's text says how many bytes). Leave `-z pac-plt`, `-z force-bti` to `pack-hardening`.
- Tests compare exact bytes with entries disassembled from a donor output: link a small program in the lab with `.work/tools` mold as in `docs/hillclimb.md`, and record the bytes and addresses in the test.

## version-tables

Outcome: `src/dynamic/versions.xsh` builds the bytes of `.gnu.version`, `.gnu.version_r` and `.gnu.version_d`.

- Pure. Input: the dynamic symbols in table order, each unversioned, defined with a version of this output (default or hidden), or needed as (library soname, version). Output: the three byte strings, the number of verneed and verdef records for DT_VERNEEDNUM and DT_VERDEFNUM, and the strings that `.dynstr` must hold. Take a function argument or a map for string offsets; do not build `.dynstr` here.
- Indices: 0 local, 1 global, verdef from 2 with the base definition first, then verneed. Order is the donor's. Hash is the SysV hash in `src/dynamic/hash.xsh`.
- Donor: `.work/src/mold/elf/chunks/versym.rs`, `verneed.rs`, `verdef.rs`.
- Tests: decode the output back with a reader written in the test; empty tables; two libraries that share a version name; hidden bit; more than 32767 versions refused.

## version-assign

Outcome: `src/version/assign.xsh` decides the version and the visibility of every exported symbol from version scripts, dynamic lists and `@` suffixes.

- Pure. Input: the parsed version scripts and dynamic lists of `src/version/`, the defined global names with their `@VERSION` or `@@VERSION` suffix if any, and a demangling function for `extern "C++"` blocks. Output per symbol: local, global unversioned, or a version index with a hidden bit; and the ordered version definitions with their parents.
- Precedence is the donor's: exact names, then patterns, then `*`; `local:` against `global:`; later against earlier. Read `parse_version_script`, `apply_version_script` and `parse_symbol_version` in `.work/src/mold/elf/passes.rs`, and state the order found in a public doc comment.
- An unknown version in a suffix is the donor's error text. A script name that matches no symbol matters for `--no-undefined-version`: report those names in the result.
- Many symbols times many patterns must stay close to linear: look exact names up in a map.

## relr

Outcome: `src/dynamic/relr.xsh` packs relative relocation offsets as RELR (`-z pack-relative-relocs`, `--pack-dyn-relocs=relr`) and as Android packed relocations (`--pack-dyn-relocs=android`).

- Pure: a sorted list of 8-byte aligned addresses gives the RELR words; the general case gives the `APS2` byte stream with signed LEB128 numbers. Return which addresses cannot be packed (unaligned).
- Donor: `.work/src/mold/elf/chunks/relrdyn.rs` and `reldyn.rs`.
- Tests decode the output with a decoder written in the test and compare with the input: empty, one, runs longer than one bitmap, gaps at the exact limits, addresses above 4 GiB.

## script-inputs

Outcome: a linker script given as an input file or found by `-l` is read as the inputs it names. The `libc.so` of glibc is such a script, so nearly every dynamic link on glibc needs this.

- `src/io/inputs.xsh` refuses scripts today. Use `src/script/parse.xsh`: INPUT, GROUP, AS_NEEDED, SEARCH_DIR, OUTPUT_FORMAT as the donor treats them, `-l` names and paths inside scripts, the script's directory and the sysroot rule for absolute paths. `-T FILE` goes the same way.
- Symbol assignments, PROVIDE and VERSION blocks go into typed fields for later units; if `src/linker/defsym.xsh` is on main, hand assignments to it. Otherwise refuse them by name.
- Bound nesting (a script that names itself) and give the donor's message for a file that is neither ELF, archive nor script.
- A shared object among the inputs stays refused by name until `dynamic-pie`; with AS_NEEDED and `-static` follow the donor.
- Donor: `.work/src/mold/elf/linker_script.rs`, `reader.rs`, `driver.rs`.

## map

Outcome: `-Map=FILE`, `--print-map`, `--trace`, `--trace-symbol`, `--print-dependencies` and `--dependency-file` write the donor's text.

- Pure functions in `src/report/` turn the resolution and the layout into lines; `src/link.xsh` prints or writes them. The map is written after the output is laid out.
- Donor: `.work/src/mold/elf/mapfile.rs`, `print_dependencies` and `write_dependency_file` in `passes.rs`, and the trace lines where files and symbols are read.
- Compare with the donor on a static link of two objects and an archive in the lab, for both processors.

## symbol-table-options

Outcome: `--discard-all`, `--discard-locals`, `--discard-none`, `--retain-symbols-file`, `--strip-debug`, `--strip-all`, `--zero-to-bss` and `-z nosectionheader` shape the output as the donor does.

- The symbol table is `src/emit/symbols.xsh`. Match the donor's rules for section symbols, `.L` names, file symbols, and symbols of discarded sections: `.work/src/mold/elf/chunks/symtab.rs` and `input_files.rs`.
- `.comment`: the donor's text and merging, see its test `comment.sh`.
- Compare the donor's and this linker's `readelf -sW` on static links in the lab, for both processors.

## icf

Outcome: `--icf=all`, `--icf=safe`, `--ignore-data-address-equality` and `--print-icf-sections` fold identical functions on static links.

- `src/resolve/icf.xsh`, pure, called after garbage collection: partition refinement over content, flags, relocations and the unwind data of each function, until stable; then map every folded section to its leader. Symbols of a folded section keep their names and move to the leader. Iteration is bounded.
- `safe` reads `.llvm_addrsig`, or without it treats every address-taken function as significant, as the donor does.
- `.eh_frame` records of folded functions are dropped; exception tables take part in the comparison.
- Donor: `.work/src/mold/elf/icf.rs`.
- Determinism: the leader is the first in input order. Test two equal chains, recursion between equal functions, equal code with different targets, and different unwind data.

## section-placement

Outcome: `--image-base`, `--physical-image-base`, `-Ttext-segment`, `--section-start` and `-Ttext`, `--section-align`, `--section-order`, `--discard-section`, `--shuffle-sections`, `--reverse-sections`, `--unique`, `--filler` and `-z keep-text-section-prefix` work on static links.

- Layout is `src/layout/arrange.xsh`; put each feature in its own file under `src/layout/` and keep the edit in `arrange.xsh` small, because `segment-options` and `thunks` edit it too.
- Shuffling is seeded: the same seed gives the same file. Without a seed the donor picks a random one; do that at the effect boundary in `src/link.xsh`.
- Donor: `passes.rs` (`sort_output_sections`, `set_osec_offsets`, `shuffle_sections`, section order parsing in `cmdline.rs`).
- Overlapping or descending placements give the donor's error.

## segment-options

Outcome: `-z max-page-size`, `-z separate-code` and its variants, `-z execstack`, `-z execstack-if-needed`, `-z stack-size`, `--no-rosegment`, `--execute-only`, `-N`, `-n`, `--spare-program-headers`, `--oformat=binary` and `--error-rwx-segments` shape the segments of static links as the donor does.

- Layout is `src/layout/arrange.xsh`; put the policy (which sections share a segment, page size, flags) in `src/layout/segments.xsh` and keep the edit in `arrange.xsh` small, because `section-placement` and `thunks` edit it too.
- The stack flag comes from `.note.GNU-stack` of the inputs and the options; warn as the donor does.
- Donor: `create_phdrs`, `to_phdr_flags` and `set_osec_offsets` in `.work/src/mold/elf/passes.rs` and `chunks/mod.rs`.
- Compare `readelf -lW` with the donor on static links in the lab, for both processors.

## thunks

Outcome: an arm64 static link whose calls reach further than 128 MiB works.

- Connect `src/layout/thunks.xsh` to layout: thunk groups become pieces of `.text` that the linker owns; `src/reloc/apply.xsh` sends an out-of-range CALL26 or JUMP26 to its entry. Without such a call the output bytes do not change.
- Thunk symbols in the symbol table as the donor names them (`NAME$thunk`): see `.work/src/mold/elf/thunks.rs` and `chunks/symtab.rs`.
- Put the glue in a new file and keep the edit in `arrange.xsh` small: `section-placement` and `segment-options` edit it too.
- Test with NOBITS-like sizes in memory where possible. A real file over 128 MiB takes long: at most one such run in the lab, not in the native tests.

## compressed-debug

Outcome: compressed debug sections are read, and `--compress-debug-sections=zlib|zstd` (with `:LEVEL`) writes them.

- XSH has no compression library. `src/elf/inflate.xsh` already reads zlib for input sections: move it to `src/codec/` rather than writing a second one, and measure it on a large section, because it goes bit by bit over lists. Write beside it, pure: zstd decompression, Adler-32, a deflate writer (fixed Huffman with a hash-chain match finder is enough), and a zstd writer (raw and RLE blocks are valid; compressed blocks if the size matters to a donor case). Every size read from the input is bounded by the section's declared size and the request's limits; damaged input is `failure.malformed`, never a runtime error.
- Inputs: SHF_COMPRESSED sections with an `Elf64_Chdr`, decompressed before merging and relocation. Output: `Chdr` with the original size and alignment; keep the plain form when compression does not make it smaller, as the donor does.
- Donor: `.work/src/mold/elf/chunks/compressed.rs`, `input_sections.rs`. Formats: RFC 1950, RFC 1951, RFC 8878.
- Test round trips, vectors produced by `llvm-objcopy --compress-debug-sections` in the lab, and every truncation of a small stream.

## separate-debug

Outcome: `--separate-debug-file[=PATH]` writes the debug sections and the symbol table to a second file and links it with `.gnu_debuglink`.

- The main file has `.gnu_debuglink` (name, padding, CRC-32 of the debug file) and no debug sections; the debug file has the section headers of the loaded sections as SHT_NOBITS, and the same build ID.
- Publish both files so that a failure leaves neither half replaced silently: write both staged files before either rename.
- Donor: `.work/src/mold/elf/chunks/gnu_debuglink.rs` and `separate_debug` in `passes.rs` and `driver.rs`.

## emit-relocs

Outcome: `--emit-relocs` keeps the relocations of a static link in `.rela.*` sections.

- Offsets are output addresses, symbols are output symbol table indices, and addends against section symbols, merged strings and `.eh_frame` are adjusted to the output.
- A relaxed instruction gets the relocation that describes what was written, or R_*_NONE, as the donor does.
- Relocations against discarded sections follow the donor: see `.work/src/mold/elf/chunks/reloc.rs`, `eh_frame_reloc.rs`.
- With `--strip-all` follow the donor's test `emit-relocs-strip-all.sh`.

## gdb-index

Outcome: `--gdb-index` writes `.gdb_index` version 7 as the donor does.

- `src/debug/`, pure: read `.debug_info` unit headers, `.debug_abbrev`, `.debug_ranges`, `.debug_rnglists`, `.debug_addr` and the GNU pubnames and pubtypes sections of the linked output, for DWARF 2 to 5, 32-bit and 64-bit. Then write the CU list, the address areas, the hash table and the constant pool.
- Every offset and count read from the input is checked. Damaged input follows the donor (warning or error with its text), never a runtime error.
- Donor: `.work/src/mold/elf/gdb_index.rs`. Leave `--compact-debug` refused.
- Compare the bytes of the section with the donor's in the lab on static links of two C++ files, for DWARF 4 and 5.

## symbol-options

Outcome: `--wrap`, `--allow-multiple-definition`, `--unresolved-symbols`, `--warn-unresolved-symbols`, `--noinhibit-exec`, `--require-defined`, `--undefined-glob`, `--init` and `--fini` work on static links.

- `defsym` implements `--defsym` and `-u` at the same time: leave those two, and expect to merge with it in `src/link.xsh` and archive selection.
- `--wrap` renames references only, also for archive selection, and treats `__real_` names as the donor does.
- Undefined and duplicate symbol messages: the donor's text with every reference up to its limit, collected in input order, all symbols in one failure.
- Donor: `passes.rs` (`claim_unresolved_symbols`, `report_undef_errors`, `check_duplicate_symbols`), `symbol.rs`, `input_files.rs`.

## gnu-property

Outcome: the `.note.gnu.property` notes of the inputs are merged into one, as the donor does, and `-z ibt`, `-z shstk`, `-z force-bti`, `-z cet-report`, `-z bti-report`, `-z gcs`, `-z gcs-report` and `-z x86-64-vN` act on it.

- `src/linker/property.xsh`, a `linker.Part`: AND features are kept only when every object has them, OR features are combined; the input notes are discarded. PT_GNU_PROPERTY covers the output note.
- Reports are a warning or an error with the donor's text.
- PLT code under these options belongs to `pack-hardening`: refuse nothing on static links, which have no PLT, but keep the refusal for other output kinds.
- Donor: `.work/src/mold/elf/chunks/note_property.rs`.

## dynamic-pie

Outcome: a dynamic PIE runs under the musl loader. Later dynamic units build on this design.

- Shared libraries become inputs next to objects: `-lc` finds `libc.so`, and its symbols satisfy references. A definition in an object beats one in a library.
- `src/linker/`: `.interp`, `.dynsym`, `.dynstr`, `.gnu.hash` and `.hash` by `--hash-style`, `.rela.dyn`, `.rela.plt`, `.plt`, `.got.plt`, and more `.dynamic` entries (NEEDED, SYMTAB, STRTAB, STRSZ, SYMENT, JMPREL, PLTREL, PLTRELSZ, PLTGOT, FLAGS, FLAGS_1).
- GOT slots of imported symbols get GLOB_DAT; PLT slots get JUMP_SLOT; absolute words get a symbolic relocation. Data references from non-PIC code need copy relocations: refuse by name until `pack-copyrel-plt`.
- Donor PLT code: the `write_plt` functions of the arch files.
- Symbol versions of musl are empty; versioned libraries are `pack-symbol-versions`.

## shared-library

Outcome: `-shared` writes a library that programs link against and `dlopen`.

- Default-visibility globals are exported and preemptible: references to them inside the library go through GOT and PLT. Hidden and internal symbols become local. Protected symbols are exported but bound locally.
- `-soname`, `-rpath` (DT_RUNPATH, or DT_RPATH with `--disable-new-dtags`), DT_INIT and DT_FINI, undefined symbols allowed unless `-z defs`.
- Thread-local storage in libraries uses the general-dynamic and TLSDESC models with DTPMOD64, DTPOFF64 and TLSDESC dynamic relocations.
- An executable that refers to library data needs a copy relocation or GOT access as its code demands.

## pack-static

Outcome: the donor's cases for static programs: IFUNC, exceptions, constructors, large alignment, `--wrap`, `--entry` pass.

List them: `awk -v want=pack-static -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-archives

Outcome: the donor's static cases for archives and undefined symbols pass. These are the cases with a static output only, so `static-gate` does not depend on dynamic linking; the dynamic-output archive cases are in `pack-archives-dynamic`.

List them: `awk -v want=pack-archives -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-archives-dynamic

Outcome: the donor's dynamic-output cases for archives and undefined symbols pass.

List them: `awk -v want=pack-archives-dynamic -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-map

Outcome: the donor's cases for `-Map`, `--print-map`, `--trace`, `--trace-symbol` and `--print-dependencies` reports pass.

List them: `awk -v want=pack-map -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-relr

Outcome: the donor's cases for packed relative relocations, `-z pack-relative-relocs`, DT_RELR pass.

List them: `awk -v want=pack-relr -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-emit-relocs

Outcome: the donor's cases for `--emit-relocs` pass.

List them: `awk -v want=pack-emit-relocs -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-thunks

Outcome: the donor's cases for arm64 range extension thunks: connect `src/layout/thunks.xsh` to layout pass.

List them: `awk -v want=pack-thunks -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-gc

Outcome: the donor's cases for `--gc-sections` with dynamic outputs and exceptions pass.

List them: `awk -v want=pack-gc -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-debug-sections

Outcome: the donor's cases for compressed debug sections in inputs and output, `--compress-debug-sections`. Check `xsht api` for zlib and zstd first; if inflate is missing, write it in `src/codec/` pass.

List them: `awk -v want=pack-debug-sections -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-separate-debug

Outcome: the donor's cases for `--separate-debug-file` pass.

List them: `awk -v want=pack-separate-debug -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-icf

Outcome: the donor's cases for identical code folding, `--icf=safe` and `--icf=all` pass.

List them: `awk -v want=pack-icf -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-weak

Outcome: the donor's cases for weak, absolute and common symbols in dynamic outputs pass.

List them: `awk -v want=pack-weak -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-gdb-index

Outcome: the donor's cases for `--gdb-index` pass.

List them: `awk -v want=pack-gdb-index -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-strip

Outcome: the donor's cases for `--strip-*`, `--retain-symbols-file`, `--discard-*`, `--exclude-libs` pass.

List them: `awk -v want=pack-strip -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-copyrel-plt

Outcome: the donor's cases for copy relocations, canonical PLT entries, GOT relaxation pass.

List them: `awk -v want=pack-copyrel-plt -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-symbol-versions

Outcome: the donor's cases for versioned symbols in libraries, `.symver`, `--default-symver` pass.

List them: `awk -v want=pack-symbol-versions -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-section-order

Outcome: the donor's cases for `--section-order`, `--image-base`, segment and section layout options pass.

List them: `awk -v want=pack-section-order -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-hardening

Outcome: the donor's cases for RELRO, `-z` options, BTI, PAC, CET, `-N`, execute-only code pass.

List them: `awk -v want=pack-hardening -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-scripts

Outcome: the donor's cases for linker scripts as inputs: connect `src/script/` to loading and symbols pass.

List them: `awk -v want=pack-scripts -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-exports

Outcome: the donor's cases for `--dynamic-list`, `--export-dynamic`, `-Bsymbolic*`, visibility, `--start-lib` pass.

List them: `awk -v want=pack-exports -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-files

Outcome: the donor's cases for `--dependency-file`, `--repro`, `--chroot`, `--version`, messages for bad files pass.

List them: `awk -v want=pack-files -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-tls

Outcome: the donor's cases for every TLS model in executables and libraries pass.

List them: `awk -v want=pack-tls -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-tls-amd64

Outcome: the x86_64 rows of the `pack-tls` cases pass natively: x86_64 general-dynamic and local-dynamic TLS in dynamic outputs, TLS descriptors, static TLS in shared libraries. On main the aarch64 rows pass while x86_64 fails with `unsupported: relocation type 19 in .text` (`R_X86_64_TLSGD` has no width/encoding in `src/reloc/amd64.xsh` once the sequence rewrite does not apply in a dynamic output), and `donor/tlsdesc` fails at runtime on x86_64. Implement the missing x86_64 TLS relocation handling in `src/reloc/amd64.xsh`, `src/reloc/tls.xsh`, `src/reloc/apply.xsh` and `src/linker/dynamicout.xsh`/`got.xsh`, keeping aarch64 behaviour. `sh dev/cases.sh @pack-tls` only judges the aarch64 rows on this host; the x86_64 rows are judged by the native x86_64 score ratchet on threadripper and by running the donor scripts in the lab with `MACHINE=x86_64 EXEC=qemu-x86_64`.

## pack-amd64-pie-copyrel

Outcome: the x86_64 rows of `donor/dso-undef`, `donor/stt-common`, `donor/common-archive`, `donor/common-ref`, `donor/common-symbols`, `donor/export-dynamic-static`, `donor/abs-error` and `donor/relro-alignment` pass natively (and the aarch64 rows stay green). On main the aarch64 rows pass; on x86_64 the first six fail with `unsupported: ... relocation type 2 against undefined symbol ... needs a copy relocation or -fPIC` (and `__ehdr_start` for `relro-alignment`): x86_64 non-PIC code in PIE outputs uses `R_X86_64_PC32`/`R_X86_64_32` directly against DSO-defined, common or linker-defined symbols, where mold creates copy relocations (or resolves the linker/common definition) instead of refusing; `donor/export-dynamic-static` fails with `R_X86_64_32 relocation against __TMC_END__ needs a copy relocation or -fPIC` in a static `-static -no-pie` link (narrow-absolute check does not exempt static/Exec resolved symbols); `donor/abs-error` expects `recompile with -fPIC` for `-pie ... -z text` with an absolute symbol on x86_64. Implement in `src/linker/dynamicout.xsh` (scan_objects copy-relocation decision and sites/narrow checks), `src/resolve/symbols.xsh` (sites for common/linker symbols), `src/linker/commons.xsh`, `src/link.xsh`, `src/reloc/apply.xsh`. No test special-cases; keep aarch64 behaviour. `sh dev/cases.sh` only judges aarch64 rows on this host: run the x86_64 donor rows in the lab with `MACHINE=x86_64 EXEC=qemu-x86_64` (cross clang) to confirm, and the native score on threadripper judges them at landing.

## pack-amd64-misc

Outcome: the x86_64 rows of `donor/icf-gcc-except-table`, `donor/icf-string-literal`, `donor/arch-x86_64-personality-endbr` and `donor/arch-x86_64-emit-relocs-relax` pass natively (and the aarch64 rows stay green). On main aarch64 passes; on x86_64: `icf-gcc-except-table` fails `grep -E 'removing .*/a.o:\(.gcc_except_table'` (ICF print line for a folded `.gcc_except_table.*`), `icf-string-literal` fails `grep '^1 foo$'` (folded function symbol/symtab entry), `arch-x86_64-personality-endbr` aborts at runtime with `what():  boom` (personality function / endbr sequence), `arch-x86_64-emit-relocs-relax` fails `grep -E 'R_X86_64_TLSGD[  ]+gd' $t/exe2.objdump` (relaxation of TLS GD sequence with emitted relocations). Implement in `src/resolve/icf.xsh`, `src/emit/*`, `src/reloc/amd64.xsh`, `src/reloc/tlsrelax.xsh`, `src/reloc/apply.xsh`, `src/layout/*`. No test special-cases. Confirm x86_64 rows in the lab with `MACHINE=x86_64 EXEC=qemu-x86_64` (cross clang; `arch-x86_64-*` scripts) and keep `sh dev/cases.sh @pack-icf @pack-hardening @pack-emit-relocs` green for aarch64.

## pack-amd64-dynamic-reloc

Outcome: the x86_64 rows of `donor/arch-x86_64-relax`, `donor/arch-x86_64-reloc`, `donor/arch-x86_64-gnu-linkonce`, `donor/arch-x86_64-comdat-early-elimination`, `donor/arch-x86_64-section-symbol-abs`, `donor/gotoff`, `donor/gotoff-error` and `donor/arch-x86_64-z-dynamic-undefined-weak` pass natively on x86_64 (aarch64 rows and all other cases stay green). Current failures on threadripper at c8b259e: `arch-x86_64-relax` — `xld: error: unsupported: a.o: relocation type 43 in .text` (x86_64 APX/GOTPCRELX-family relocation, e.g. R_X86_64_CODE_4_GOTPCRELX etc.); `arch-x86_64-reloc` — `unsupported: /tmp/cc*.o: relocation type 32 in .text` (R_X86_64_SIZE32 / SIZE64 (32, 33) not implemented); `arch-x86_64-gnu-linkonce` — `duplicate symbol: b.o: a.o: __x86.get_pc_thunk.bx` (GNU linkonce (`STB_GNU_UNIQUE`/SHT_GROUP with GRP_COMDAT linkonce?) thunk symbols across objects, need section group linkonce dedup); `arch-x86_64-comdat-early-elimination` — `b.o: bar refers to a discarded COMDAT section probably due to an ODR violation` (donor keeps the section/symbol instead of erroring in the early-elimination case, read the script); `arch-x86_64-section-symbol-abs` — `a relocation against  in a section the output drops` (relocation against a section symbol whose section is dropped but is absolute? read script); `gotoff` — `grep '^42 1$'` runtime mismatch (GOTOFF relocations for x86_64); `gotoff-error` — expected donor error wording `against preemptible symbol .foo. can not be used; recompile with -fPIC, or make the symbol non-preemptible`; `arch-x86_64-z-dynamic-undefined-weak` — expected donor wording `cannot create a copy relocation for foo`. Implement in `src/reloc/amd64.xsh`, `src/reloc/apply.xsh`, `src/reloc/pie.xsh`, `src/linker/dynamicout.xsh`, `src/resolve/*`, `src/layout/*`. No test special-cases; keep aarch64 behavior. Confirm the x86_64 rows in the lab with a `linux/amd64` container or qemu-x86_64 (the threadripper native score judges at landing); keep `sh dev/cases.sh @pack-dynamic` green.

## pack-amd64-dynamic-layout

Outcome: the x86_64 rows of `donor/arch-x86_64-large-bss`, `donor/arch-x86_64-linker-script-nested-target`, `donor/arch-x86_64-mergeable-strings-nonalloc`, `donor/arch-x86_64-note`, `donor/arch-x86_64-note2`, `donor/arch-x86_64-eh-frame-hdr-order`, `donor/arch-x86_64-icf-fde-padding`, `donor/arch-x86_64-tbss-only`, `donor/large-alignment`, `donor/large-alignment-dso` and `donor/compressed-alloc-section` pass natively on x86_64 (aarch64 rows and all other cases stay green). Current failures on threadripper at c8b259e: `arch-x86_64-large-bss` / `large-alignment` / `large-alignment-dso` runtime grep mismatches (large BSS / alignment > page: maybe x86_64 layout alignment or entry); `arch-x86_64-linker-script-nested-target` — `library not found: ../b.o` (relative path in nested linker script resolved against output rather than script dir); `arch-x86_64-mergeable-strings-nonalloc` — `grep -F '03000000 00000000 ffffffff ffffffff'` (non-alloc mergeable string section content); `arch-x86_64-note` — `section .note.nonalloc of type 7 that is not loaded` (SHT_NOTE non-alloc section refused; should be kept/dropped per donor); `arch-x86_64-note2` — `warning: entry symbol is not defined: _start` (donor links without that warning or the script expects otherwise; read script); `arch-x86_64-eh-frame-hdr-order` and `arch-x86_64-icf-fde-padding` — `symbol referring to .eh_frame is not supported: cie` (relocation/symbol against CIE in .eh_frame for x86_64); `arch-x86_64-tbss-only` — `.data overlaps earlier output` (tbss-only layout bug); `compressed-alloc-section` — expected warning `allocated section is compressed` missing (SHF_COMPRESSED on alloc section). Implement in `src/reloc/apply.xsh`, `src/layout/arrange.xsh`, `src/layout/merge.xsh`, `src/layout/placement.xsh`, `src/emit/sections.xsh`, `src/io/scripts.xsh`/`src/io/inputs.xsh`, `src/script/*`, `src/elf/object.xsh`, `src/linker/ehframe.xsh`, `src/link.xsh`. No test special-cases. Confirm x86_64 rows in a linux/amd64 container or qemu-x86_64; keep `sh dev/cases.sh @pack-dynamic` green.

## pack-amd64-tls-large

Outcome: the x86_64 rows of `donor/arch-x86_64-tls-gd-mcmodel-large`, `donor/arch-x86_64-tls-gd-to-ie` and `donor/arch-x86_64-tls-ld-mcmodel-large` pass natively on x86_64 (aarch64 rows stay green). On threadripper they fail at run time: `arch-x86_64-tls-gd-mcmodel-large` (`grep '1 2 3 4 5 6'`), `arch-x86_64-tls-gd-to-ie` (`grep '1 2 3'`), `arch-x86_64-tls-ld-mcmodel-large` (`grep '3 5 3 5'`): the large-code-model general-dynamic/initial-exec TLS sequences (GOT-relative LEA `R_X86_64_GOTPC32`/`GOT64`/`PLTOFF64` forms, GOTTPOFF/TPOFF64, module blocks and relaxation of GD->IE/LE for mcmodel=large) produce wrong runtime values or fail to relax. Read the three scripts in the lab (`sh dev/lab.sh sh -c 'cat /opt/donor/tests/elf/arch-x86_64-tls-gd-to-ie.sh'` etc.) and x86_64 assembly sequences; fix in `src/reloc/amd64.xsh`, `src/reloc/tls.xsh`, `src/reloc/tlsrelax.xsh`, `src/reloc/tlscheck.xsh`, `src/reloc/apply.xsh`, `src/linker/got.xsh`, `src/linker/dynamicout.xsh`, `src/layout/arrange.xsh`. Confirm with a linux/amd64 container (gcc 15) running the three donor scripts with `MACHINE=x86_64 XLD_LINKER=xld`. Keep `sh dev/cases.sh @pack-tls` green; the native score confirms.

## pack-amd64-exception

Outcome: the x86_64 row of `donor/exception` passes natively (aarch64 stays green). On threadripper it fails at run time: `exception.sh: line 34: Aborted $QEMU $t/exe4` — read the script (`sh dev/lab.sh sh -c 'cat /opt/donor/tests/elf/exception.sh'`) to find what exe4 is (a throw/catch across shared library or `-no-pie` variant) and fix the x86_64 exception/unwind/eh_frame or runtime layout cause in `src/linker/ehframe.xsh`, `src/reloc/amd64.xsh`, `src/reloc/apply.xsh`, `src/layout/arrange.xsh`, `src/linker/dynamicout.xsh`, `src/emit/*`. Confirm in a linux/amd64 container with gcc 15 and `MACHINE=x86_64 XLD_LINKER=xld bash /opt/donor/tests/elf/exception.sh`. Keep `sh dev/cases.sh @pack-gc` green on aarch64.

## pack-amd64-apx-relax

Outcome: `donor/arch-x86_64-relax` passes natively on x86_64 (aarch64 and other cases stay green). On threadripper at 835dbe1 it fails at `grep -E 'lea \s*0x.+\(%rip\),%r16 .*<foo>' $t/log`: the donor links `mov foo@gotpcrel(%rip), %r16..%r31` (APX extended GPRs, `-Wa,-mrelax-relocations=yes`) against a locally defined `foo` and expects every `R_X86_64_GOTPCRELX`-family relocation (the REX2/EVEX forms: `R_X86_64_CODE_4_GOTPCRELX`/`CODE_5`/`CODE_6` or whatever gcc emits for r16..r31 and the `call *`/`jmp *` forms) to relax its `mov`/`call`/`jmp` to a `lea` (and `nop` for call/jmp?) exactly like the classic `mov -> lea` relaxation; the APX-register forms are not relaxed (or encoded wrong). Read `/opt/donor/tests/elf/arch-x86_64-relax.sh` in the lab for the full register list and expected disassembly (classic r0-r15 pass). Implement in `src/reloc/amd64.xsh` (width/reference/relaxation kinds), `src/reloc/apply.xsh` (relaxation rewrite of 6/7-byte REX2/EVEX encodings to `lea`), and check `got.relaxation` in `src/linker/got.xsh`, adding unit tests. Verify in the lab with a `linux/amd64` Alpine container with gcc 15 (run `MACHINE=x86_64 XLD_LINKER=xld bash /opt/donor/tests/elf/arch-x86_64-relax.sh` from a temp dir with `ld`/`mold` symlinks to /xld/dev/lab/ld.sh) and `sh dev/cases.sh @pack-dynamic @pack-weak @pack-archives-dynamic @pack-exports @pack-icf @pack-hardening @pack-emit-relocs ladder/50-dynamic-pie ladder/51-shared-library ladder/52-dlopen`; the threadripper native score confirms.

## pack-needed

Outcome: the donor's cases for `--as-needed`, `-rpath`, `-soname`, `-init`, `-z` flags that set `.dynamic` entries pass.

List them: `awk -v want=pack-needed -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-relocatable

Outcome: the donor's cases for `-r` with groups, exceptions, notes, merging pass.

List them: `awk -v want=pack-relocatable -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-diagnostics

Outcome: the donor's cases for wording of errors and warnings, `--warn-*`, `--unresolved-symbols`, demangled names pass.

List them: `awk -v want=pack-diagnostics -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-version-scripts

Outcome: the donor's cases for `--version-script`: connect `src/version/` to exported symbols pass.

List them: `awk -v want=pack-version-scripts -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-non-utf8

Outcome: the donor's cases for non-UTF-8 file paths and symbol names pass. They need argv and linker-script tokens that are not valid UTF-8; XSH presents process arguments as `Str` and rejects them (`xsh: argument N is not valid UTF-8`), so these wait on an upstream XSH byte-path argument channel. `src/script/tokens.xsh` also refuses a non-UTF-8 token.

## pack-dynamic

Outcome: the donor's cases for the remaining donor cases pass.

List them: `awk -v want=pack-dynamic -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## static-gate

Every ladder and static case passes natively on both processors: `make score` on an amd64 and an arm64 host. The same inputs give the same bytes on macOS, amd64 and arm64.

## dynamic-gate

Every counted case passes natively on both processors.

## performance

Measure against mold and lld on the workloads of `docs/qualification.md`, fix what profiling shows, and repeat the gates after each change.

## perf-emit-phases

Split `XLD_TIMING`'s `emit` mark into `relocate`, `pack` and `emit`: `relocate` after every chunk's piece bytes (including `--emit-relocs` preparation) are computed, `pack` after chunk contents, compression, gaps and program headers are packed into runs at their offsets, and `emit` after the symbol table, section header table, file header and trailing bytes are serialized. `image.image` composes the three with identical bytes. `dev/perf-report.xsh` lists the new marks.

## perf-columnar

Experimental columnar symbol and relocation tables using XSH dense scalar lists: keep the record types in `src/contracts/object.xsh` and their typed accessors, add column storage (`List[Int]` columns for numeric fields, side lists for names and string-bearing places) with `at(index) -> Symbol` and field accessors that preserve semantics, a round-trip equality test, and reduced kernels with scaling curves across symbol and relocation counts; measure against the record implementation on the local XSH pair, then on the runtime fixture.

## perf-substrate-adopt

Needs an XSH release whose pin carries `bytes.read_le`/`read_be`/`read_signed`, `bytes.with_le`/`with_be`/`with_bytes` (in-place copy-on-write writes), `Path.name_bytes`/`basename_bytes`/`ext_bytes`/`with_ext_bytes`, `FsEntry.name_bytes` and shared/frozen list iteration (XSH master `12107b5fc`). Once `tools.toml` is bumped to that release and both lab images are rebuilt and the lab locks refrozen: replace `bytes.unpack_le`/`unpack_be` in the hot paths with the allocation-free `bytes.read_le`/`read_be` (start with `src/elf/fields.xsh` and `src/elf/object.xsh`'s relocation reader), use in-place `bytes.with_le`/`with_bytes` in `src/reloc/apply.xsh`'s `relocated` buffer construction where the bytes are uniquely owned, and use the byte-native `Path` accessors in `src/io/host_paths.xsh`. Keep output bytes identical (the ratchet's output SHA-256 must not move), add `tests/elf/fields_test.xsh`, re-run `make check`, the native scores on both processors and `make perf --record` on both hosts, and record the per-phase deltas against the `ceb66f6` baseline in `docs/performance.md` and `conformance/perf.tsv`.

## bald-frontier

Evaluation lane for Bald (`kevinheavey/bald`), a pinned research reference and performance competitor, never a donor or oracle: mold stays the primary donor. Independently reproduce Bald's benchmarked numbers at the benchmarked pin in `evaluation/bald/pins.tsv` (`021e02c5dfd30f9225bf32293f0b38f5630bf27a`) and evaluate its ELF differential corpus and independent validators, without touching `conformance/cases.tsv` or `conformance/passing.tsv`. First slice: `sh dev/bald-repro.sh measure` runs the runtime fixture through mold, bald-elf and xld in paired alternating rounds at the same thread count and records wall time, RSS and output SHA-256 with the pin in the header; compare the mold-relative ratio with Bald's reported figure. Next: port Bald's A/A controls and raw-sample reporting, then run its ELF differential cases and validators against xld outputs and file discrepancies as independent findings decided by the authority hierarchy in `docs/qualification.md`.

## native-coverage

Profile-weighted native compilation coverage of the unchanged linker, the canonical XSH native metric (principal steering): the share of exclusive CPU time, from `xsht profile --json` of `xsh src/main.xsh` on the runtime fixture, spent in functions `native-lex package` compiles, including the interpreter-to-native boundary overhead once it can be measured. `evaluation/native/coverage.xsh` computes it from the profile, the compiled names and the `interpreted:` lines, and ranks translator admission gaps by the exclusive time they would unlock (start with Bytes parameters, module-qualified calls, comprehensions, record iteration, enum tags and Result patterns on the actual top hotspots). Re-record `evaluation/native/coverage.tsv` at every pin (`sh dev/native-coverage.sh record ...`), rebuild `native-program` after each translator tranche and measure the end-to-end fixture change; never rewrite xld code to fit translator limits.

## crabc-static

Outcome: the pinned Crabc static sysroot qualifies as a target cell. `crabc.lock` pins the static archives and the XSH release receipts that XSH `release-07c42cdad` names (crabc release `9e3b3d6cb8670098d07a99885dc77a82e5821e3d`; x86_64 `f71ca9c5…` 2,006,896 B, aarch64 `c3aee4fa…` 1,997,368 B). `sh dev/crabc.sh` fetches the archive and receipts with digest checks; `dev/lab/crabc.xsh` extracts the archive inside the lab, verifies the sysroot manifest (every listed file's SHA-256, no unlisted entries), the receipts and every `libc.a` member against the release receipts, and mirrors the sealed driver's static PIE (`rcrt1.o`, `-static -pie`) and static Executable (`crt1.o`, `-static`) link plans. It compiles `tests/crabc/` fixtures with the driver's compile flags, links every row of `conformance/crabc.tsv` twice with xld and once with mold 3.1.0 on the native host, and requires byte-identical xld outputs, `verify.xsh` acceptance, `compare.xsh` equivalence or only the known static-PIE table omissions, and identical runtime behaviour. Receipts and explicit omissions are in `evaluation/crabc/README.md`.

## crabc-dynamic

Qualify crabc's loader and CRT. The owner-named release `9e3b3d6cb8670098d07a99885dc77a82e5821e3d` publishes `crabc-dynamic-<triple>-unknown-linux-musl.tar.xz` for both targets (x86_64 `5c964a96…` 2,275,348 B, aarch64 `26715898…` 2,407,108 B) with `lib/ld-crabc-<machine>.so.1`, `usr/lib/libc.so`, `Scrt1.o`, `crabc-dynamic-attach.o` and `crt1.o`, and buildlib's `crabc.acquire`/`shared_link` already verify that layout. The product's `dynamic-product-state.json` reports `campaign_complete: false` and `allocator_promoted: false`, so crabc's own loader/CRT qualification is still open and this unit stays blocked on it. When it clears, pin the dynamic archives and qualify xld links that name the loader and libc in isolated roots (interpreter, RELRO/BIND_NOW, GNU properties, TLS, init/fini arrays, loader lifecycle) per `docs/qualification.md`.

## buildlib

Opt-in buildlib integration on disposable builds. buildlib currently links with mold or ld.lld; its Crabc static/dynamic acquisition and link receipts live in `src/buildlib/xsh/crabc*.xsh`, and it has no xld provider or adapter. xld's CLI already takes the captured C and rustc argvs of the non-production experiment (`evaluation/buildlib/README.md`). Next step: with an approved change to the buildlib repository, add an explicit per-task xld linker provider (compiler-driver adapter, no global symlink), include engine/runtime/sysroot in cache keys, record dual-link receipts and explicit mold rescue, and run it on a disposable build clone.

## hardening

Hardening parity is a gate before any fleet canary. `dev/lab/verify.xsh` rejects an image whose `PT_GNU_RELRO` is missing, is not page aligned at its end, does not cover the sections the loader makes read-only after relocation (`.data.rel.ro*`, `.dynamic`, `.got`, `.got.plt` under BIND_NOW, `.toc`, `.openbsd.randomdata`, the init/fini/preinit arrays, `.tdata`), is not covered by a load segment or lacks the `.relro_padding` zero tail, whose BIND_NOW request leaves `.got.plt` outside the region, or whose static PIE has no `.rela.dyn`; `dev/lab/verify-controls.sh` mutates a good image into each failure. A static Executable gets the same RELRO region and section order as the position-independent kinds, as the donor's default `-z relro` produces.

## canary

Isolated fleet canary. Gated on `buildlib`, `performance`, `crabc-static` and `hardening`: `hardening` and `crabc-static` now pass their checks, but buildlib is not integrated and the measured links remain far outside the canary performance targets (workload 1 is ~48-58x mold wall time at ~4.2x RSS; workload 2 lua is ~5x wall at ~6x RSS). No canary is proposed until buildlib provides the opt-in dual-link path and the performance gate is met on representative links.

## self-host

Link the XSH runtime with xld, and rebuild with it. The non-production Buildlib workload 1 already links the complete XSH runtime closure with xld for x86_64 and aarch64 and its outputs run (`xsh --version` and the smoke checks are identical; `evaluation/buildlib/README.md`). Once the canary gate clears, the next step is Stage 2/3: run the xld-linked runtime to re-link identical inputs, compare canonical outputs and behaviour, and verify recovery with the seed. Full source-bootstrap Stage 4 — linking XSH artifacts directly from the typed API with no external linker — stays blocked on XSH native/AOT object emission; the translator currently packages hybrid functions, not standalone objects.

## macho

Native Mach-O arm64, a separate track. Owner-scoped only: a separate SDK/ABI, code signing, dyld and runtime gates precede implementation, and the donor's `macho/` is beta. No xld Mach-O work starts before the ELF gates and an explicit owner scope; this unit stays blocked. Next step is owner scoping of the target, toolchain and signing environment.
