##! What a caller asks for. The command line and in-process callers build the same Request.
##!
##! Every field except `inputs` and `limits` has a default, so a caller names only what it changes. A field holds what
##! the command line said, not what the linker does with it: `link.refuse_unimplemented` refuses each field that a
##! stage cannot honor yet. A `Bool?` or `Int?` field that is null means the option was not given and the donor's
##! default, which can depend on the output kind, applies.

## The output's processor.
export enum Machine { Amd64, Arm64 }

## One change to the reader state that applies to the inputs after it.
export enum InputState {
  WholeArchive(Bool),
  AsNeeded(Bool),
  StaticLinking(Bool),
  PushState,
  PopState,
  StartLib,
  EndLib,
}

## One input in command-line order. Order decides archive selection and section order.
## `Library` is the NAME of `-lNAME`, searched in `Request.library_paths`; `Script` is the file of `-T`.
export enum Input {
  File(Str),
  Library(Str),
  Script(Str),
  StartGroup,
  EndGroup,
  State(InputState),
}

## What the output is. Without `-static`, `-pie`, `-shared` or `-r`, objects alone link as `Exec`.
export enum OutputKind { Static, StaticPie, Exec, Pie, Shared, Relocatable }

## The note of a build id: none, a digest of the output, random bytes or fixed bytes.
export enum BuildId { NoId, Md5, Sha1, Sha256, Uuid, Hex(Bytes) }

## Which symbols and sections `-s` and `-S` remove.
export enum Strip { KeepAll, StripDebug, StripAll }

## Which defined symbols bind locally in a shared output.
export enum Bsymbolic { BindNone, BindAll, BindFunctions, BindNonWeak, BindNonWeakFunctions }

## Which hash tables a dynamic output carries.
export enum HashStyle { HashSysv, HashGnu, HashBoth, HashNone }

## Which functions identical code folding merges.
export enum Icf { IcfOff, IcfSafe, IcfAll }

## How `.debug_*` sections are compressed.
export enum DebugCompression { DebugPlain, DebugZlib(Int), DebugZstd(Int) }

## How far apart code and data pages are kept.
export enum PageSplit { PagesOverlap, PagesSplitCode, PagesSplitAll }

## How a property report is treated: not at all, a warning, or an error.
export enum ReportKind { ReportNone, ReportWarning, ReportError }

## The AArch64 guarded control stack marking.
export enum Gcs { GcsImplicit, GcsNever, GcsAlways }

## Whether and how input sections are reordered.
export enum Shuffle { InOrder, ShuffledRandomly, ShuffledSeed(Int), Reversed }

## How dynamic relocations are packed.
export enum PackRelocs { PackNone, PackRelr, PackAndroid, PackAndroidRelr }

## Where a report goes.
export enum ReportTo { ToStdout, ToFile(Str) }

## An entry of `--section-order`.
export enum SectionOrder { OrderSection(Str), OrderGroup(Str), OrderAddress(Int), OrderAlign(Int), OrderSymbol(Str) }

## The right-hand side of `--defsym`.
export enum DefsymValue { DefsymAddress(Int), DefsymSymbol(Str) }

## A source of dynamic symbol patterns, in command-line order.
export enum DynamicList { DynamicFile(Str), DynamicPattern(Str) }

## `--defsym=NAME=VALUE`.
export type Defsym = {name: Str, value: DefsymValue}

## Bounds on untrusted input. Exceeding one is LinkError.Limit.
export type Limits = {
  input_bytes: Int = 4294967296,
  output_bytes: Int = 4294967296,
  sections: Int = 4194304,
  symbols: Int = 67108864,
  relocations: Int = 268435456,
}

const DEFAULT_KIND = Static
const DEFAULT_BUILD_ID = NoId
const DEFAULT_STRIP = KeepAll
const DEFAULT_BSYMBOLIC = BindNone
const DEFAULT_ICF = IcfOff
const DEFAULT_DEBUG = DebugPlain
const DEFAULT_PAGES = PagesOverlap
const DEFAULT_REPORT = ReportNone
const DEFAULT_GCS = GcsImplicit
const DEFAULT_SHUFFLE = InOrder
const DEFAULT_PACK = PackNone

## A complete link request. A null machine takes the first object's.
## Options that carry no field are in `src/cli/table.xsh` as ignored: the donor ignores them or they cannot change the output.
export type Request = {
  machine: Machine? = null,
  inputs: List[Input],
  output: Str = "a.out",
  entry: Str = "_start",
  limits: Limits,
  output_kind: OutputKind = DEFAULT_KIND,
  library_paths: List[Str] = [],
  sysroot: Str? = null,
  directory: Str? = null,
  chroot: Str? = null,
  dynamic_linker: Str? = null,
  soname: Str? = null,
  rpaths: List[Str] = [],
  enable_new_dtags: Bool = true,
  build_id: BuildId = DEFAULT_BUILD_ID,
  strip: Strip = DEFAULT_STRIP,
  discard_all: Bool = false,
  discard_locals: Bool = true,
  retain_symbols_file: Str? = null,
  emit_relocs: Bool = false,
  relocatable_merge_sections: Bool = false,
  gc_sections: Bool = false,
  gc_keep_exported: Bool = false,
  print_gc_sections: ReportTo? = null,
  icf: Icf = DEFAULT_ICF,
  print_icf_sections: ReportTo? = null,
  ignore_data_address_equality: Bool = false,
  init: Str? = null,
  fini: Str? = null,
  undefined: List[Str] = [],
  undefined_globs: List[Str] = [],
  require_defined: List[Str] = [],
  unique_globs: List[Str] = [],
  wrap: List[Str] = [],
  trace_symbols: List[Str] = [],
  trace: Bool = false,
  defsyms: List[Defsym] = [],
  allow_multiple_definition: Bool = false,
  report_undefined: Bool? = null,
  error_unresolved: Bool = true,
  allow_shlib_undefined: Bool? = null,
  noinhibit_exec: Bool = false,
  fatal_warnings: Bool = false,
  no_warnings: Bool = false,
  demangle: Bool = true,
  warn_common: Bool = false,
  warn_rwx_segments: Bool? = null,
  error_rwx_segments: Bool = false,
  warn_textrel: Bool = false,
  warn_shared_textrel: Bool = false,
  export_dynamic: Bool = false,
  bsymbolic: Bsymbolic = DEFAULT_BSYMBOLIC,
  version_scripts: List[Str] = [],
  dynamic_list: List[DynamicList] = [],
  dynamic_list_data: Bool = false,
  exclude_libs: List[Str] = [],
  filters: List[Str] = [],
  auxiliaries: List[Str] = [],
  audit: List[Str] = [],
  depaudit: List[Str] = [],
  default_symver: Bool = false,
  hash_style: HashStyle? = null,
  eh_frame_hdr: Bool? = null,
  relax: Bool = true,
  apply_dynamic_relocs: Bool = true,
  pack_dyn_relocs: PackRelocs = DEFAULT_PACK,
  use_android_relr_tags: Bool = false,
  undefined_version: Bool = false,
  package_metadata: Bytes? = null,
  image_base: Int? = null,
  physical_image_base: Int? = null,
  ttext_segment: Int? = null,
  section_start: Map[Int] = {},
  section_align: Map[Int] = {},
  section_order: List[SectionOrder] = [],
  discard_sections: List[Str] = [],
  filler: Int? = null,
  spare_dynamic_tags: Int = 5,
  spare_program_headers: Int = 0,
  omagic: Bool = false,
  nmagic: Bool = false,
  oformat_binary: Bool = false,
  rosegment: Bool = true,
  execute_only: Bool = false,
  zero_to_bss: Bool = false,
  compact_debug: Bool = false,
  compress_debug_sections: DebugCompression = DEFAULT_DEBUG,
  shuffle_sections: Shuffle = DEFAULT_SHUFFLE,
  repro: Bool = false,
  color_diagnostics: Bool = false,
  start_stop: Bool = false,
  gdb_index: Bool = false,
  print_dependencies: Bool = false,
  dependency_file: ReportTo? = null,
  map: ReportTo? = null,
  separate_debug_file: Str? = null,
  z_now: Bool? = null,
  z_relro: Bool? = null,
  z_execstack: Bool = false,
  z_execstack_if_needed: Bool = false,
  z_text: Bool = false,
  z_origin: Bool = false,
  z_nodefaultlib: Bool = false,
  z_global: Bool = false,
  z_initfirst: Bool = false,
  z_interpose: Bool = false,
  z_delete: Bool = true,
  z_dlopen: Bool = true,
  z_dump: Bool = true,
  z_copyreloc: Bool = true,
  z_keep_text_section_prefix: Bool = false,
  z_max_page_size: Int? = null,
  z_separate_code: PageSplit = DEFAULT_PAGES,
  z_stack_size: Int = 0,
  z_start_stop_visibility_protected: Bool = false,
  z_sectionheader: Bool = true,
  z_rodynamic: Bool = false,
  z_rewrite_endbr: Bool = false,
  z_dynamic_undefined_weak: Bool? = null,
  z_ibt: Bool = false,
  z_shstk: Bool = false,
  z_force_bti: Bool = false,
  z_pac_plt: Bool = false,
  z_gcs: Gcs = DEFAULT_GCS,
  z_cet_report: ReportKind = DEFAULT_REPORT,
  z_bti_report: ReportKind? = null,
  z_gcs_report: ReportKind? = null,
  z_gcs_report_dynamic: ReportKind? = null,
  z_x86_64_isa_level: Int = 0,
}
