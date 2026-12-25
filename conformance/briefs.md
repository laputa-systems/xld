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

Outcome: the donor's cases for archives and undefined symbols pass.

List them: `awk -v want=pack-archives -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

If a few cases remain that need a feature far from this pack, commit what passes, and report those cases with the reason. The coordinator then narrows the pack.

## pack-run

Outcome: the donor's cases for the `-run` mode, which runs a command with this linker substituted. Refusing it by name is right until the owner admits it: report rather than implement pass.

List them: `awk -v want=pack-run -f dev/packs.awk conformance/packs.tsv conformance/cases.tsv`. Take them in groups by cause, not one by one; `docs/hillclimb.md` says how to read a failure. Commit after each group.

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

## crabc-static

Qualify the crabc static sysroot the owner names. Blocked: no artifact is pinned.

## crabc-dynamic

Qualify crabc's loader and CRT. Blocked on the owner's upstream qualification.

## buildlib

Opt-in buildlib integration on disposable builds. Blocked: it changes another repository, which needs the owner.

## canary

Isolated fleet canary. Blocked: needs the owner.

## self-host

Link the XSH runtime with xld, and rebuild with it. Blocked on XSH native emission.

## macho

Native Mach-O arm64, a separate track. Blocked: needs the owner.
